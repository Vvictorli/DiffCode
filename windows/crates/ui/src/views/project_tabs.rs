//! The projects as tabs along the top of the window (#64): a row over every panel, with the caption buttons at its
//! end. A tab shows its project's (or group's) changes and how far its branch is ahead or behind; its × takes it out of
//! DiffCode. The less used are behind a button after the tabs, and every project, searched, behind the arrow.

use super::components::{self, ViewState};
use super::sidebar;
use crate::app::project_tabs::{Tab, TabDrag, TabKind};
use crate::app::{App, MenuItem};
use crate::core::lang::l;
use crate::core::lf;
use crate::geom::{Color, Point, Rect, Size};
use crate::icons::Icon;
use crate::input::{Event, Key, MouseButton};
use crate::paint::{Overflow, Weight};
use crate::platform::Platform;
use crate::ui::{layer, Align, Id, Ui};
use crate::widgets::{badge, icon_button};

const LEAST: f32 = 112.0;
const MOST: f32 = 232.0;
const GAP: f32 = 4.0;

/// The row's height: the top bar's, so the caption buttons sit in it as they do in a panel's header.
pub fn height(ui: &Ui) -> f32 {
    super::caption::bar_height(ui)
}

/// What a tab shows, gathered before it is measured and drawn.
struct Look {
    name: String,
    icon: Option<(crate::paint::ImageSource, Size)>,
    group: bool,
    changes: usize,
    extras: String,
    error: Option<String>,
    waiting: bool,
    tip: String,
}

fn look(app: &mut App, ui: &mut Ui, tab: &Tab) -> Look {
    let changes: usize = tab.projects.iter().filter_map(|id| app.project(*id)).map(|p| p.changed_files().len()).sum();
    let waiting = tab.projects.iter().any(|id| app.terminals.needs_attention(*id));
    let mut tip = crate::core::ssh::display(&tab.path);
    match &tab.kind {
        TabKind::Group(folder, _) => {
            let n = tab.projects.iter().filter_map(|id| app.project(*id)).filter(|p| p.worktree_of.is_none()).count();
            tip.push('\n');
            tip.push_str(&if n == 1 { l("1 repository", "1 个仓库") } else { lf!("{n} repositories", "{n} 个仓库") });
            if changes > 0 {
                tip.push_str(&lf!(" · {changes} changes", " · 共 {changes} 处改动"));
            }
            Look { name: crate::app::group_name(folder), icon: None, group: true, changes, extras: String::new(), error: None, waiting, tip }
        }
        TabKind::Project(id) => {
            let thumbnailer = app.icon_thumbnailer.clone().flatten();
            if let Some(p) = app.project_mut(*id) {
                p.look_for_icon(thumbnailer, false);
                if !p.icon_pictures.is_empty() {
                    p.take_icon(ui.backend);
                }
            }
            let Some(p) = app.project(*id) else {
                return Look { name: String::new(), icon: None, group: false, changes, extras: String::new(), error: None, waiting, tip };
            };
            let mut extras = Vec::new();
            if p.status.ahead > 0 {
                extras.push(format!("↑{}", p.status.ahead));
            }
            if p.status.behind > 0 {
                extras.push(format!("↓{}", p.status.behind));
            }
            let branch = p.branch_label();
            if !branch.is_empty() {
                tip.push('\n');
                tip.push_str(&branch);
            }
            if changes > 0 {
                tip.push_str(&lf!(" · {changes} changes", " · {changes} 处改动"));
            }
            Look { name: p.name.clone(), icon: p.icon.clone(), group: false, changes, extras: extras.join(" "), error: p.error_message.clone(), waiting, tip }
        }
    }
}

fn badge_width(ui: &mut Ui, text: &str) -> f32 {
    let t = ui.theme;
    ui.text_width(text, t.font_w(11.0, Weight::Semibold)).max(t.s(8.0)) + t.s(10.0)
}

/// How wide a tab is: what it holds, within bounds; the name gives way first.
fn width(ui: &mut Ui, look: &Look, active: bool) -> f32 {
    let t = ui.theme;
    let mut w = t.s(10.0) + t.s(16.0) + t.s(7.0);
    let font = name_font(ui, active);
    w += ui.text_width(&look.name, font).ceil();
    if !look.extras.is_empty() {
        w += t.s(6.0) + ui.text_width(&look.extras, t.font_w(10.5, Weight::Medium)).ceil();
    }
    if look.error.is_some() {
        w += t.s(6.0) + t.s(13.0);
    } else if look.changes > 0 {
        w += t.s(6.0) + badge_width(ui, &look.changes.to_string());
    }
    w += t.s(4.0) + t.s(18.0) + t.s(5.0);
    w.clamp(t.s(LEAST), t.s(MOST))
}

fn name_font(ui: &Ui, active: bool) -> crate::paint::Font {
    ui.theme.font_w(12.5, if active { Weight::Semibold } else { Weight::Medium })
}

pub fn tab_bar(app: &mut App, vs: &mut ViewState, ui: &mut Ui, platform: &mut dyn Platform, rect: Rect, caption_w: f32) {
    let _ = vs;
    let t = ui.theme;
    if app.icon_thumbnailer.is_none() {
        app.icon_thumbnailer = Some(platform.thumbnailer());
    }
    ui.fill(rect, t.sidebar);
    ui.hline(rect.x, rect.bottom() - 1.0, rect.w, t.border);
    let cy = rect.center().y;
    let tabs = app.project_tabs();
    let active = app.active_tab();
    // The tabs in the row: those not set aside, and the one on screen if it is.
    let shown: Vec<&Tab> = tabs.iter().filter(|tab| !tab.aside || Some(&tab.key) == active.as_ref()).collect();
    let aside: Vec<&Tab> = tabs.iter().filter(|tab| tab.aside).collect();

    // At the end: every project, searched.
    let mut right = rect.right() - caption_w - t.s(6.0);
    let all = Rect::new(right - t.s(28.0), cy - t.s(13.0), t.s(28.0), t.s(26.0));
    let open = app.tabs.list.is_some();
    if icon_button(ui, Id::new("tabs-all"), all, Icon::ChevronDown, &l("All Projects", "所有项目"), true, open).clicked {
        if open {
            close_list(app);
        } else {
            app.tabs.list = Some(all);
            app.project_search = Some(Default::default());
            app.focus_request = Some(crate::app::ids::project_search());
        }
    }
    right = all.x - t.s(4.0);

    // The less used, behind a button that lists them; a tab dropped on it goes there.
    let mut aside_button: Option<Rect> = None;
    if !aside.is_empty() || app.tabs.drag.is_some() {
        let n = aside.len();
        let text = if n == 0 { l("Less Used", "不常用") } else { lf!("Less Used · {n}", "不常用 · {n}") };
        let font = t.font_w(11.5, Weight::Medium);
        let w = ui.text_width(&text, font).ceil() + t.s(20.0);
        let b = Rect::new(right - w, cy - t.s(12.0), w, t.s(24.0));
        let hit = ui.interact(Id::new("tabs-aside"), b);
        let target = app.tabs.drag.is_some() && b.contains(ui.mouse());
        let fill = if target { t.accent.alpha(0.18) } else if hit.hovered { t.hover } else { t.text.alpha(0.05) };
        ui.round(b, t.s(6.0), fill);
        ui.label_with(b, &text, font, if target { t.accent } else { t.text2 }, Align::Center, Overflow::Clip);
        let changes: usize = aside.iter().flat_map(|tab| tab.projects.iter()).filter_map(|id| app.project(*id)).map(|p| p.changed_files().len()).sum();
        let mut tip = l("Less used projects · drag a tab here to set it aside", "不常用的项目 · 把标签拖到这里即可放进不常用");
        if changes > 0 {
            tip = format!("{tip}\n{}", lf!("{changes} changes in them", "其中共有 {changes} 处改动"));
        }
        ui.tooltip(&hit, &tip);
        if hit.clicked && !aside.is_empty() {
            let items = aside_menu(app, &aside);
            app.open_menu(Point::new(b.x, b.bottom() + t.s(4.0)), items);
        }
        aside_button = Some(b);
        right = b.x - t.s(6.0);
    }

    // The tabs, scrolled sideways when they do not fit; the add button follows the last.
    let plus_w = t.s(28.0);
    let area = Rect::new(rect.x + t.s(8.0), rect.y, (right - plus_w - t.s(4.0) - rect.x - t.s(8.0)).max(0.0), rect.h);
    let looks: Vec<Look> = shown.iter().map(|tab| look(app, ui, tab)).collect();
    let widths: Vec<f32> = looks.iter().zip(&shown).map(|(look, tab)| width(ui, look, Some(&tab.key) == active.as_ref())).collect();
    let total = widths.iter().sum::<f32>() + GAP * widths.len().saturating_sub(1) as f32;
    let most = (total - area.w).max(0.0);
    if let Some(delta) = ui.scroll_target(Id::new("tabs-scroll"), area) {
        app.tabs.scroll += if delta.x.abs() > delta.y.abs() { delta.x } else { delta.y };
    }
    let lefts: Vec<f32> = widths.iter().scan(0.0, |x, w| {
        let at = *x;
        *x += w + GAP;
        Some(at)
    }).collect();
    // Another tab on screen: the row scrolls to it.
    if active != app.tabs.revealed {
        if let Some(i) = shown.iter().position(|tab| Some(&tab.key) == active.as_ref()) {
            app.tabs.scroll = app.tabs.scroll.min(lefts[i]).max(lefts[i] + widths[i] - area.w);
        }
        app.tabs.revealed = active.clone();
    }
    let dragging = app.tabs.drag.clone();
    if dragging.is_some() {
        // Near an end the row scrolls along.
        let mouse = ui.mouse();
        if mouse.x < area.x + t.s(24.0) && app.tabs.scroll > 0.0 {
            app.tabs.scroll -= t.s(8.0);
            ui.request_repaint();
        } else if mouse.x > area.right() - t.s(24.0) && app.tabs.scroll < most {
            app.tabs.scroll += t.s(8.0);
            ui.request_repaint();
        }
    }
    app.tabs.scroll = app.tabs.scroll.clamp(0.0, most);
    let offset = app.tabs.scroll;

    let mut picked: Option<String> = None;
    let mut closed: Option<String> = None;
    ui.clipped(area, |ui| {
        for (i, tab) in shown.iter().enumerate() {
            let r = Rect::new(area.x + lefts[i] - offset, rect.y, widths[i], rect.h);
            if r.right() < area.x || r.x > area.right() {
                continue;
            }
            let is_active = Some(&tab.key) == active.as_ref();
            let dragged = dragging.as_ref().is_some_and(|d| d.key == tab.key);
            let (hit, close) = draw_tab(ui, tab, &looks[i], r, is_active, dragged);
            if close {
                closed = Some(tab.key.clone());
            } else if hit.clicked && dragging.is_none() {
                picked = Some(tab.key.clone());
            }
            if hit.secondary {
                tab_menu(app, tab, ui.mouse());
            }
            if dragging.is_none() && hit.dragging && (ui.mouse().x - ui.press_pos().x).abs() >= t.s(5.0) {
                app.tabs.drag = Some(TabDrag { key: tab.key.clone(), roots: tab.roots.clone(), path: tab.path.clone(), aside: tab.aside });
            }
        }
    });

    // Tabs cut off at an end fade out there, so the row reads as one that scrolls.
    let fade = t.s(18.0);
    for k in 0..6 {
        let a = 1.0 - k as f32 / 6.0;
        let w = fade / 6.0;
        if offset > 0.5 {
            ui.fill(Rect::new(area.x + k as f32 * w, rect.y, w.ceil(), rect.h - 1.0), t.sidebar.alpha(a));
        }
        if offset < most - 0.5 {
            ui.fill(Rect::new(area.right() - (k + 1) as f32 * w, rect.y, w.ceil(), rect.h - 1.0), t.sidebar.alpha(a));
        }
    }

    // Where a dragged tab would go: before the tab whose middle is past the pointer, or onto the less used.
    if let Some(drag) = dragging {
        let mouse = ui.mouse();
        let onto_aside = aside_button.is_some_and(|b| b.contains(mouse));
        let mut before: Option<usize> = None;
        for (i, tab) in shown.iter().enumerate() {
            if tab.aside {
                continue;
            }
            if area.x + lefts[i] - offset + widths[i] / 2.0 > mouse.x {
                before = Some(i);
                break;
            }
        }
        if !onto_aside {
            let kept_end = shown.iter().enumerate().filter(|(_, tab)| !tab.aside).map(|(i, _)| lefts[i] + widths[i] + GAP).fold(0.0, f32::max);
            let x = area.x - offset + before.map_or(kept_end, |i| lefts[i]) - GAP / 2.0;
            if x >= area.x - 1.0 && x <= area.right() + 1.0 {
                ui.round(Rect::new(x - 1.0, cy - t.s(10.0), 2.0, t.s(20.0)), 1.0, t.accent);
            }
        }
        let released = matches!(ui.event, Some(Event::MouseUp { button: MouseButton::Left, .. })) || !ui.st.buttons[0];
        if released {
            app.tabs.drag = None;
            if onto_aside {
                if !drag.aside {
                    app.set_aside(drag.path.clone(), true);
                }
            } else {
                if drag.aside {
                    app.set_aside(drag.path.clone(), false);
                }
                let target = before.map(|i| shown[i].roots[0]);
                app.move_projects_before(&drag.roots, target);
            }
        }
    }

    // The add button, after the last tab or at the end of their room.
    let plus_x = (area.x + total - offset + GAP).min(area.right() + t.s(4.0));
    sidebar::add_button(app, ui, Rect::new(plus_x, cy - t.s(13.0), plus_w, t.s(26.0)));

    if let Some(key) = closed {
        app.close_tab(&key);
    } else if let Some(key) = picked {
        app.pick_tab(&key);
    }
}

/// One tab. Returns its response and whether its × was clicked.
fn draw_tab(ui: &mut Ui, tab: &Tab, look: &Look, r: Rect, active: bool, dragged: bool) -> (crate::ui::Response, bool) {
    let t = ui.theme;
    let pill = r.inset_xy(0.0, t.s(5.0));
    let hit = ui.interact(Id::new("project-tab").with(&tab.key), pill);
    let fill = if active {
        t.selection
    } else if hit.hovered {
        t.hover
    } else {
        Color::TRANSPARENT
    };
    if fill.a > 0.0 {
        ui.round(pill, t.s(7.0), fill);
    }
    let cy = pill.center().y;
    let s = t.s(16.0);
    let mark = Rect::new(pill.x + t.s(10.0), cy - s / 2.0, s, s);
    if look.group {
        ui.round(mark, s * 0.28, t.chip);
        ui.icon(Icon::Folder, mark.inset(t.s(3.0)), t.text2);
    } else if let Some((image, size)) = &look.icon {
        components::project_icon(ui, mark, image, *size);
    } else {
        components::avatar(ui, mark, &look.name);
    }
    if look.waiting {
        // A terminal in it rings for attention (an agent waiting on you).
        let d = t.s(7.0);
        let dot = Rect::new(mark.right() - d * 0.6, mark.y - d * 0.4, d, d);
        ui.painter.fill_ellipse(dot.center(), d / 2.0 + 1.0, d / 2.0 + 1.0, if active { t.selection } else { t.sidebar });
        ui.painter.fill_ellipse(dot.center(), d / 2.0, d / 2.0, Color::hex(if t.dark { 0xFF9F0A } else { 0xFF9500 }));
    }

    // From the right: the ×, then the count (or a warning), then ahead and behind; the name takes what is left.
    let close = Rect::new(pill.right() - t.s(5.0) - t.s(18.0), cy - t.s(9.0), t.s(18.0), t.s(18.0));
    let mut right = close.x - t.s(4.0);
    let mut close_clicked = false;
    if active || hit.hovered || ui.is_hovered(Id::new("tab-close").with(&tab.key)) {
        let c = ui.interact(Id::new("tab-close").with(&tab.key), close);
        if c.hovered {
            ui.round(close, t.s(4.0), t.text.alpha(0.1));
        }
        ui.icon(Icon::Dismiss, close.inset(t.s(4.5)), if c.hovered { t.text } else { t.text2 });
        let tip = match tab.kind {
            TabKind::Group(..) => l("Remove the group from DiffCode", "从 DiffCode 中移除这个分组"),
            TabKind::Project(_) => l("Remove from DiffCode · the folder stays as it is", "从 DiffCode 中移除 · 文件夹不受影响"),
        };
        ui.tooltip(&c, &tip);
        close_clicked = c.clicked;
    }
    if let Some(message) = &look.error {
        let s = t.s(13.0);
        let w = Rect::new(right - s, cy - s / 2.0, s, s);
        ui.icon(Icon::Warning, w, Color::hex(0xF0A030));
        let hover = ui.interact(Id::new("tab-error").with(&tab.key), w.inset(-t.s(3.0)));
        ui.tooltip(&hover, message);
        right = w.x - t.s(6.0);
    } else if look.changes > 0 {
        let (fill, color) = if active { (t.accent, t.on_accent) } else { (t.chip, t.text2) };
        let b = badge(ui, right, cy, &look.changes.to_string(), fill, color);
        right = b.x - t.s(6.0);
    }
    if !look.extras.is_empty() {
        let font = t.font_w(10.5, Weight::Medium);
        let w = ui.text_width(&look.extras, font).ceil();
        ui.label_with(Rect::new(right - w, pill.y, w + 1.0, pill.h), &look.extras, font, t.text2, Align::Left, Overflow::Clip);
        right -= w + t.s(6.0);
    }
    let x = mark.right() + t.s(7.0);
    ui.label_with(Rect::new(x, pill.y, (right - x).max(0.0), pill.h), &look.name, name_font(ui, active), t.text, Align::Left, Overflow::Ellipsis);
    if dragged {
        ui.round(pill, t.s(7.0), t.sidebar.alpha(0.55));
    }
    if !close_clicked {
        ui.tooltip(&hit, &look.tip);
    }
    (hit, close_clicked)
}

/// A tab's right-click: the menu its row has in the list.
fn tab_menu(app: &mut App, tab: &Tab, at: Point) {
    match &tab.kind {
        TabKind::Group(folder, members) => sidebar::group_menu(app, folder.clone(), members.clone(), at),
        TabKind::Project(id) => {
            let has_children = tab.projects.len() > 1;
            sidebar::project_menu(app, *id, at, has_children, false, true);
        }
    }
}

/// The less used, to open one, and to take them all back.
fn aside_menu(app: &App, aside: &[&Tab]) -> Vec<MenuItem> {
    let mut items = Vec::new();
    for tab in aside {
        let name = match &tab.kind {
            TabKind::Group(folder, _) => crate::app::group_name(folder),
            TabKind::Project(id) => app.project(*id).map(|p| p.name.clone()).unwrap_or_default(),
        };
        let changes: usize = tab.projects.iter().filter_map(|id| app.project(*id)).map(|p| p.changed_files().len()).sum();
        let key = tab.key.clone();
        let mut item = MenuItem::new(name, move |app| app.pick_tab(&key));
        if changes > 0 {
            item = item.shortcut(changes.to_string());
        }
        items.push(item);
    }
    items.push(MenuItem::separator());
    items.push(MenuItem::new(l("Move All Out of Less Used", "全部移出不常用"), |app| app.bring_all_back()));
    items
}

fn close_list(app: &mut App) {
    app.tabs.list = None;
    app.end_project_search();
}

/// Every project, dropped down from the arrow at the row's end: the sidebar's list with its search, over the window.
pub fn all_projects(app: &mut App, vs: &mut ViewState, ui: &mut Ui, platform: &mut dyn Platform) {
    let Some(anchor) = app.tabs.list else { return };
    if !app.uses_tabs() {
        app.tabs.list = None;
        return;
    }
    let t = ui.theme;
    let window = ui.bounds();
    let w = t.s(320.0).min(window.w - t.s(16.0));
    let top = anchor.bottom() + t.s(4.0);
    // As tall as what it lists, the projects found while searching.
    let query = app.project_query();
    let lines = if query.is_empty() { app.project_lines() } else { app.project_lines_matching(&app.project_matches(&query)) };
    let (kept, aside) = app.project_sections(lines);
    let rows = (kept.len() + aside.len() + usize::from(!aside.is_empty())).max(1);
    let want = t.s(44.0) + rows as f32 * t.s(42.0) + t.s(12.0);
    let h = want.min(window.h - top - t.s(12.0)).max(t.s(120.0));
    let panel = Rect::new((anchor.right() - w).max(t.s(8.0)), top, w, h).snapped(ui.painter.scale());
    let before = (app.selected, app.group_in_view());
    let mut close = false;
    ui.with_layer(layer::POPUP, |ui| {
        // A press anywhere else closes it (the arrow's own click toggles it).
        if let Some(Event::MouseDown { pos, .. }) = ui.event {
            if !panel.contains(pos) && !anchor.contains(pos) && app.menu.is_none() {
                close = true;
            }
        }
        if let Some((Key::Escape, mods)) = ui.key() {
            if mods.none() {
                close = true;
                ui.consume();
            }
        }
        components::popup_panel(ui, panel, t.s(10.0));
        ui.block(Id::new("tabs-all-panel"), panel);
        let field = Rect::new(panel.x + t.s(8.0), panel.y + t.s(8.0), panel.w - t.s(16.0), t.s(26.0));
        if app.project_search.is_none() {
            app.project_search = Some(Default::default());
        }
        sidebar::search_field(app, ui, platform, field);
        let list = Rect::new(panel.x, field.bottom() + t.s(8.0), panel.w, (panel.bottom() - field.bottom() - t.s(12.0)).max(0.0));
        ui.clipped(list, |ui| sidebar::projects(app, vs, ui, list, None));
    });
    // Picked (a click, or Enter in the search), or the search ended with Escape.
    let picked = (app.selected, app.group_in_view()) != before;
    if close || picked || app.project_search.is_none() {
        close_list(app);
    }
}
