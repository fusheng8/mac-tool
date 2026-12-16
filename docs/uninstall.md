# 应用卸载与残留核对

## 建议流程

1. 在「工具 → 应用卸载」选择目标，先检查应用路径与安装来源。有多个同名副本时，确认要移除的具体位置。
2. 在预览中选择「仅应用」「应用与缓存」或「完整清理」。按路径、大小、时间和提示逐项核对，可以取消勾选附属文件。完整清理仍会保留仅供核对的项目。
3. 确认后再执行。运行中的应用先请求正常退出。系统组件、受保护路径或要求使用官方卸载器的应用会被拦截。
4. 检查「卸载历史」。对成功移入当前用户废纸篓且身份仍匹配的项目，可以逐项恢复。原位置已被占用、原父目录消失、路径出现符号链接或文件身份变化时会拒绝恢复。Homebrew 命令、进程操作和系统注册状态无法用这个入口撤销。
5. 对以前手动删除的应用，使用「残留扫描」查看可能无主的文件。此入口仅在 Finder 中定位，不会把结果加入删除队列。未挂载的外置磁盘、受限目录或已改名的组件都可能影响判断。

## 项目调研与本项目的处理

| 参考 | 借鉴的方案 | 在 Mac助手中的处理 |
| --- | --- | --- |
| [Mole](https://github.com/tw93/Mole#uninstall) | 卸载预览、路径筛选、同一应用的多个副本 | 结合 Launch Services 和安装目录核对 Bundle ID。发现副本或扫描超时时保留共享数据及相关配置。 |
| [TidyLeft](https://github.com/seanay-sys/tidyleft) | 用内嵌组件、运行状态和签名证据降低孤儿文件误判 | 读取插件、XPC、登录项、Helper 和 Framework 标识，检查签名中的 App Group。组件候选和共享容器留给用户核对。 |
| [Pearcleaner](https://github.com/alienator88/Pearcleaner#features) | 单独查找可疑残留、区分包管理器安装来源 | 将残留扫描与卸载执行分开。结合已安装、运行中与已注册应用过滤候选。该项目采用 fair-code 许可，仅作行为参考。 |
| [Homebrew Cask Cookbook](https://docs.brew.sh/Cask-Cookbook#stanza-zap) | zap 会清除普通卸载保留的状态，可能波及共享文件 | 普通卸载默认不加 zap。仅在完整清理、没有副本风险且主动勾选时启用。Homebrew 自行执行的清理不受文件勾选范围约束。 |

实现集中在 [扫描证据](../Sources/MacToolApp/ApplicationUninstaller+Evidence.swift)、[卸载计划](../Sources/MacToolApp/ApplicationUninstaller+Plan.swift)、[路径保护](../Sources/MacToolApp/ApplicationUninstaller+Protection.swift)及[执行阶段](../Sources/MacToolApp/ApplicationUninstaller+Execution.swift)。测试使用临时应用包、临时目录和模拟环境，不需要卸载真实应用。
