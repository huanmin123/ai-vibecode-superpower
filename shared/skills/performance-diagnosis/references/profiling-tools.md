# 观测方法与工具

先复用已有日志、指标、调用链和采样文件。只为能改变结论的疑点选工具。新增采集前核对版本、目标进程或实例、授权、采样窗口、开销和停止条件。附加进程、堆转储或详细追踪可能造成暂停、额外负载或泄露业务数据。限制采集范围，脱敏后引用。工具不可用或采集失败时保留错误和覆盖缺口。

## 先区分症状

- 服务看[四个黄金信号](https://sre.google/sre-book/monitoring-distributed-systems/)中的延迟、流量、错误和饱和度。分开成功、失败、超时和被拒绝的请求。核对样本量和采样偏差，用原始分布或兼容直方图看尾延迟，不平均各实例的 P99。
- 资源按 [USE 方法](https://www.brendangregg.com/usemethod.html)查利用率、饱和与错误。结合排队和等待时间识别短暂饱和。利用率高但目标持续满足时，核实余量再判断。
- 跨服务可用 OpenTelemetry 已有埋点和 Jaeger、SkyWalking 等追踪系统。核对上下文传播、异步边界和缺失片段。火焰图先看采样事件及单位，CPU 样本宽度代表被采到的计算工作，锁、I/O 或调度等待另看阻塞栈和时间线。

## 按缺失证据选工具

| 需要区分 | 可用证据 |
| --- | --- |
| JVM 热点、分配、暂停或锁 | JFR 事件与 GC 日志、async-profiler 采样，特定方法调用可用 Arthas 定向观察 |
| Go 计算、阻塞或调度 | [pprof](https://go.dev/doc/diagnostics) 的 CPU、heap、block、mutex 与执行 trace。核实相应采样已开启，注意同时采集的干扰 |
| Python、Node.js、.NET 运行时 | Python 用 py-spy 或 cProfile 查调用，Memray 查分配。Node.js 用 CPU Profile、事件循环延迟和 Heap Snapshot 区分计算与对象滞留。.NET 用 [dotnet-counters](https://learn.microsoft.com/en-us/dotnet/core/diagnostics/dotnet-counters) 看趋势，dotnet-trace 查事件 |
| 系统与容器 | Linux 先看 vmstat、iostat、pidstat 与 cgroup 统计，按需用 perf 或 eBPF 定位栈和等待。Windows 可用性能监视器与 WPR/WPA，macOS 可用 Instruments |
| SQL、锁与计划 | 用慢查询和语句聚合查频率与总成本，结合锁等待视图和执行计划。区分估算和实际执行，[PostgreSQL EXPLAIN ANALYZE](https://www.postgresql.org/docs/current/sql-explain.html) 会执行语句，不能当作只读查看 |
| Redis 或 Elasticsearch | 结合 INFO、LATENCY 和客户端耗时。[SLOWLOG](https://redis.io/docs/latest/commands/slowlog/) 不含客户端通信，[搜索 Profile](https://www.elastic.co/docs/reference/elasticsearch/rest-apis/search-profile) 有额外开销，不能解释网络、排队与协调节点合并耗时 |
| 页面和客户端 | 真实用户数据按设备分组看 LCP、INP 等，用 [DevTools Performance](https://developer.chrome.com/docs/devtools/performance/reference/) 与 Network 对齐交互、主线程和资源。Lighthouse 用于受控复现。移动端可用 Perfetto 或 Instruments 检查帧与调度 |

## 读懂压测结果

对 k6、Locust、JMeter 等工具的结果先核对目标和实际到达率、完成量、错误、未发出的请求和施压端余量。模拟固定用户数与模拟外部固定到达率是[不同负载模型](https://grafana.com/docs/k6/latest/using-k6/scenarios/concepts/open-vs-closed/)。等待上一轮完成才发下一轮时，系统变慢可能使发压同步下降，掩盖高峰排队。
