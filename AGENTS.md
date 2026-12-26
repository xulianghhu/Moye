# 墨叶 v2 协作约定

`main` 保留已发布的 1.5.2。`develop/v2` 是集成线，功能从共同基线分支开发；由协调者安排汇合，不默认推送、发版或修改 `main`。

| 范围 | 责任 |
| --- | --- |
| `engine/Cargo.toml`、`engine/Cargo.lock`、`moye-model`、`moye-layout`、`moye-edition`、`moye-bridge`、本页及三份设计规范 | Agent 1：契约、排版、旧书保版与原生桥 |
| `engine/crates/moye-import`、`engine/crates/moye-export` | Agent 2：格式解析、写出及其 crate 内依赖 |
| `app/` | Agent 3：Dart 绑定、Flutter 交互、绘制与五端构建 |
| `tests/`、`benchmarks/`、`docs/testing.md` | Agent 4：独立回归、长书基准与说明 |

先读 [架构](docs/architecture.md)、[接口](docs/api.md)、[排版](docs/typography.md)。跨界变更先协调，尤其是字段、单位、索引、ABI 和依赖。工作区已自动纳入 `engine/crates/*`，新增包在自己的清单中引用 `moye-model.workspace = true`、`moye-layout.workspace = true`；不要创建空目录占位。新依赖可在本地重新解析，向集成方说明，由共享配置负责人统一更新并提交工作区锁文件。

新增或修改功能时，必须在同一变更中同步更新[使用手册](docs/user-guide.md)的对应章节，按需说明操作入口、使用方法、默认值、平台与版本限制，并更新相关图示。正式版与开发版（含试用版）分列，未发布功能不得写成正式版已有功能。仅更新 `README.md` 或 `CHANGELOG.md` 不能代替更新手册。

在 `engine/` 执行 `cargo fmt --all -- --check`、`cargo test --workspace --locked`；引入新包尚未合锁时先不加 `--locked`。行为变更在所属 crate 补针对性用例，不将 `target/`、工具链、下载缓存或个人配置入库。没有实机验证的端不得标为已支持。
