# Java 定义跳转

macOS 直接下载版支持在本地 Java 文件中进行定义、实现与引用跳转：
- `⌘ + 左键` 点击调用处（如 `a.aaa()`）：跳转到定义；
- `⌘ + 左键` 点击定义处（如方法、类或字段声明本身）：自动查找所有引用（单处直接跳转，多处弹出带代码预览的引用列表）；
- `⌥⌘ + 左键`（或点击行号旁蓝色实现箭头 / 快捷键 `⌥⌘I` / 右键「跳转到实现」）：在接口、抽象方法或调用处直接跳转到实现类 / 实现方法，多处结果直接在该行下方弹出可筛选浮窗，单击即跳；
- 快捷键 `⌥⌘U`（或右键「查找引用」）：在任意位置查找全部引用；
- 默认按 `⌥⌘←` 返回上一个位置；上述快捷键均可在 `⌘/` 面板中自定义。

普通文件和工作区 Diff 的右侧可以跳转。统一 Diff 中新增行和未改动行使用工作区源码位置；删除行、历史提交、暂存快照和 SSH 文件会提示不支持。

## 语言服务

使用 [java-analyzer](https://github.com/l0ng-ai/java-analyzer)，通过 stdio LSP 通信。查找顺序：

1. `DIFFCODE_JAVA_ANALYZER` 指定的可执行文件。
2. 应用包里的 `Contents/Helpers/java-analyzer`（若打包时放入）。
3. shell 的 PATH 和 `~/.local/bin/java-analyzer`。

例如从源码运行：

```sh
DIFFCODE_JAVA_ANALYZER=/absolute/path/to/java-analyzer swift run Dif /path/to/repository
```

本机需要 JDK。Maven／Gradle 项目导入可能调用相应构建工具解析依赖。服务仅在第一次请求跳转时启动，首次查询等待工程导入，默认超时 60 秒。切换项目或退出时结束服务；浏览仓库不会自动启动分析进程。

查询使用当前屏幕文本，包含尚未保存的编辑。多个定义使用选择对话框；依赖库／JDK 源码可以在同一查看器中只读打开。定义按 UTF-16 行列精确定位；文件切换或编辑后，旧查询结果不会触发导航。

## 构建与验证

```sh
swift test
DIFFCODE_TEST_JAVA_ANALYZER=/absolute/path/to/java-analyzer swift test --filter JavaLanguageServiceTests
Scripts/build-app.sh
```

普通测试使用临时文件和模拟 stdio 进程，真实服务集成测试在未设置 `DIFFCODE_TEST_JAVA_ANALYZER` 时跳过。集成测试覆盖跨文件解析、未保存文本和 JDK 源码导航。

`Scripts/build-app.sh` 不会下载或自动打包 java-analyzer。可以使用已安装的服务，或在签名之前将匹配平台的二进制放入 `Contents/Helpers/java-analyzer`。重新打包时应同时附上上游和依赖所要求的许可证及归属声明。

已有 debug hooks 增加：`cmddefinition:7,16` 在第 7 行第 16 列发出 ⌘ 点击，`definitionstate` 输出当前文件、行列及返回历史长度，可用于验证真实窗口行为。

## 当前边界

目前只实现 Java 定义跳转，不包括跳到实现、查引用或历史提交的独立索引。分析准确性以 java-analyzer 对当前项目的支持为准。
