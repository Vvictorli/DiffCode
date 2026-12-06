//! Export as PDF on Windows (#42): Direct2D draws each sheet into a command list, and a print control hands the
//! sheets, as vector pages with their fonts, to the "Microsoft Print to PDF" printer, whose output goes to the file.

use std::path::Path;
use std::rc::Rc;
use std::sync::atomic::{AtomicI32, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use diffcode_core::lang::l;
use diffcode_ui::geom::Size;
use diffcode_ui::platform::PdfDocument;
use windows::core::{implement, w, Interface, GUID, HSTRING, PCWSTR};
use windows::Win32::Foundation::{CloseHandle, E_NOTIMPL, HANDLE, HMODULE};
use windows::Win32::Globalization::{GetLocaleInfoEx, LOCALE_IPAPERSIZE, LOCALE_RETURN_NUMBER};
use windows::Win32::Graphics::Direct2D::Common::{D2D1_COLOR_F, D2D_SIZE_F};
use windows::Win32::Graphics::Direct2D::{
    ID2D1Factory1, ID2D1RenderTarget, D2D1_COLOR_SPACE_SRGB, D2D1_DEVICE_CONTEXT_OPTIONS_NONE, D2D1_PRINT_CONTROL_PROPERTIES,
    D2D1_PRINT_FONT_SUBSET_MODE_DEFAULT,
};
use windows::Win32::Graphics::Direct3D::{D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP};
use windows::Win32::Graphics::Direct3D11::{D3D11CreateDevice, ID3D11Device, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_SDK_VERSION};
use windows::Win32::Graphics::Dxgi::IDXGIDevice;
use windows::Win32::Storage::Xps::Printing::{
    IPrintDocumentPackageStatusEvent, IPrintDocumentPackageStatusEvent_Impl, IPrintDocumentPackageTargetFactory,
    PrintDocumentPackageCompletion_Completed, PrintDocumentPackageCompletion_InProgress, PrintDocumentPackageStatus,
    PrintDocumentPackageTargetFactory,
};
use windows::Win32::System::Com::{
    CoCreateInstance, CoWaitForMultipleHandles, IConnectionPointContainer, IDispatch_Impl, IStream, ITypeInfo, CLSCTX_INPROC_SERVER,
    DISPATCH_FLAGS, DISPPARAMS, EXCEPINFO,
};
use windows::Win32::System::Threading::{CreateEventW, SetEvent};
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Shell::SHCreateStreamOnFileEx;

use super::render::{DxBackend, DxPainter};

/// The printer that writes PDF files, which Windows 10 and 11 have unless it was taken out.
const PRINTER: PCWSTR = w!("Microsoft Print to PDF");
/// `STGM_CREATE | STGM_WRITE | STGM_SHARE_EXCLUSIVE`, and `FILE_ATTRIBUTE_NORMAL`.
const CREATE_FOR_WRITING: u32 = 0x1000 | 0x1 | 0x10;
const NORMAL_FILE: u32 = 0x80;
/// The longest the printer may take over a file.
const PATIENCE: Duration = Duration::from_secs(180);

/// The paper people print on here: Letter where the region's settings say so, else A4.
pub fn paper() -> Size {
    let mut data = [0u16; 2];
    let read = unsafe { GetLocaleInfoEx(PCWSTR::null(), LOCALE_IPAPERSIZE | LOCALE_RETURN_NUMBER, Some(&mut data)) };
    let size = u32::from(data[0]) | (u32::from(data[1]) << 16);
    // 1 is Letter, 5 Legal (Letter's width); 9 is A4.
    if read > 0 && (size == 1 || size == 5) {
        diffcode_ui::platform::LETTER
    } else {
        diffcode_ui::platform::A4
    }
}

/// How the print job ended, as the printer tells it.
struct Outcome {
    completion: AtomicI32,
    status: AtomicI32,
    done: isize,
}

#[implement(IPrintDocumentPackageStatusEvent)]
struct StatusEvents {
    outcome: Arc<Outcome>,
}

impl IDispatch_Impl for StatusEvents_Impl {
    fn GetTypeInfoCount(&self) -> windows::core::Result<u32> {
        Ok(0)
    }

    fn GetTypeInfo(&self, _: u32, _: u32) -> windows::core::Result<ITypeInfo> {
        Err(E_NOTIMPL.into())
    }

    fn GetIDsOfNames(&self, _: *const GUID, _: *const PCWSTR, _: u32, _: u32, _: *mut i32) -> windows::core::Result<()> {
        Err(E_NOTIMPL.into())
    }

    fn Invoke(&self, _: i32, _: *const GUID, _: u32, _: DISPATCH_FLAGS, _: *const DISPPARAMS, _: *mut VARIANT, _: *mut EXCEPINFO, _: *mut u32) -> windows::core::Result<()> {
        Err(E_NOTIMPL.into())
    }
}

impl IPrintDocumentPackageStatusEvent_Impl for StatusEvents_Impl {
    fn PackageStatusUpdated(&self, status: *const PrintDocumentPackageStatus) -> windows::core::Result<()> {
        let Some(status) = (unsafe { status.as_ref() }) else { return Ok(()) };
        if status.Completion != PrintDocumentPackageCompletion_InProgress {
            self.outcome.status.store(status.PackageStatus.0, Ordering::SeqCst);
            self.outcome.completion.store(status.Completion.0, Ordering::SeqCst);
            unsafe {
                let _ = SetEvent(HANDLE(self.outcome.done as *mut _));
            }
        }
        Ok(())
    }
}

fn device(kind: D3D_DRIVER_TYPE) -> Option<ID3D11Device> {
    let mut device = None;
    unsafe {
        D3D11CreateDevice(None, kind, HMODULE::default(), D3D11_CREATE_DEVICE_BGRA_SUPPORT, None, D3D11_SDK_VERSION, Some(&mut device), None, None).ok()?;
    }
    device
}

/// Writes `document` to a PDF file at `path`, on the paper the region uses.
pub fn write_pdf(backend: &Rc<DxBackend>, path: &Path, document: &mut dyn PdfDocument) -> Result<(), String> {
    let failed = |e: windows::core::Error| e.message();
    unsafe {
        let wic = backend.wic().ok_or_else(|| l("Pictures can't be decoded on this PC.", "这台电脑无法解码图片。"))?;
        let factory: ID2D1Factory1 = backend.d2d.cast().map_err(failed)?;
        // A graphics card when there is one, else drawing in software.
        let device = device(D3D_DRIVER_TYPE_HARDWARE).or_else(|| device(D3D_DRIVER_TYPE_WARP)).ok_or_else(|| l("Direct3D isn't available.", "Direct3D 不可用。"))?;
        let dxgi: IDXGIDevice = device.cast().map_err(failed)?;
        let d2d = factory.CreateDevice(&dxgi).map_err(failed)?;
        let context = d2d.CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE).map_err(failed)?;

        let _ = std::fs::remove_file(path);
        let stream: IStream = SHCreateStreamOnFileEx(&HSTRING::from(path), CREATE_FOR_WRITING, NORMAL_FILE, true, None).map_err(failed)?;
        let targets: IPrintDocumentPackageTargetFactory = CoCreateInstance(&PrintDocumentPackageTargetFactory, None, CLSCTX_INPROC_SERVER).map_err(failed)?;
        let job = HSTRING::from(path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default());
        let target = targets.CreateDocumentPackageTargetForPrintJob(PRINTER, &job, &stream, None).map_err(|_| {
            l(
                "Microsoft Print to PDF isn't installed on this PC (it can be turned on in Windows Features). Export as HTML and print it from a browser instead.",
                "这台电脑没有安装 Microsoft Print to PDF（可以在“Windows 功能”里打开）。也可以导出为 HTML，再用浏览器打印。",
            )
        })?;

        // The printer says when the file is written.
        let done = CreateEventW(None, true, false, None).map_err(failed)?;
        let outcome = Arc::new(Outcome { completion: AtomicI32::new(-1), status: AtomicI32::new(0), done: done.0 as isize });
        let events: IPrintDocumentPackageStatusEvent = StatusEvents { outcome: outcome.clone() }.into();
        let point = target.cast::<IConnectionPointContainer>().and_then(|c| c.FindConnectionPoint(&IPrintDocumentPackageStatusEvent::IID));
        let cookie = point.as_ref().ok().and_then(|p| p.Advise(&events).ok());

        let result = (|| -> Result<(), String> {
            let properties = D2D1_PRINT_CONTROL_PROPERTIES {
                fontSubset: D2D1_PRINT_FONT_SUBSET_MODE_DEFAULT,
                rasterDPI: 300.0,
                colorSpace: D2D1_COLOR_SPACE_SRGB,
            };
            let control = d2d.CreatePrintControl(&wic, &target, Some(&properties)).map_err(failed)?;
            let sheet = paper();
            let pages = document.paginate(sheet, backend.as_ref());
            for index in 0..pages {
                let list = context.CreateCommandList().map_err(failed)?;
                context.SetTarget(&list);
                context.BeginDraw();
                context.Clear(Some(&D2D1_COLOR_F { r: 1.0, g: 1.0, b: 1.0, a: 1.0 }));
                {
                    let target: ID2D1RenderTarget = context.cast().map_err(failed)?;
                    let mut painter = DxPainter::for_print(backend.clone(), target);
                    document.paint(index, &mut painter, backend.as_ref());
                }
                context.EndDraw(None, None).map_err(failed)?;
                list.Close().map_err(failed)?;
                control.AddPage(&list, D2D_SIZE_F { width: sheet.w, height: sheet.h }, None, None, None).map_err(failed)?;
            }
            control.Close().map_err(failed)?;
            if cookie.is_none() {
                return Ok(());
            }
            let start = Instant::now();
            while outcome.completion.load(Ordering::SeqCst) < 0 {
                if start.elapsed() > PATIENCE {
                    return Err(l("The printer took too long to write the file.", "打印机写文件的时间太长了。"));
                }
                // Lets the printer's calls in while waiting.
                let _ = CoWaitForMultipleHandles(0, 200, &[done]);
            }
            if outcome.completion.load(Ordering::SeqCst) != PrintDocumentPackageCompletion_Completed.0 {
                let status = windows::core::HRESULT(outcome.status.load(Ordering::SeqCst));
                return Err(if status.is_err() { status.message() } else { l("The printer stopped before the file was written.", "打印机没写完文件就停下了。") });
            }
            Ok(())
        })();

        if let (Ok(point), Some(cookie)) = (&point, cookie) {
            let _ = point.Unadvise(cookie);
        }
        let _ = CloseHandle(done);
        drop(target);
        drop(stream);
        if result.is_err() {
            let _ = std::fs::remove_file(path);
        }
        result
    }
}
