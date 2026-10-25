# 本地接口性能实测

这是合成目录与真实 PostgreSQL 的局部基准，不是 NAS 整机压测或生产 SLA。

## 环境与方法

- Python 3.13.5；可见 CPU 数 4；PostgreSQL 16 + pgvector；普通 Docker 数据卷。
- httpx ASGITransport 调用实际接口和数据库，绕过网络；没有启动生命周期后台工作线程。
- 每视频一个帧记录，没有真实媒体、向量、OCR、演员或标签数据；批次内时间戳相同。因此这不是所有真实库分布的代表。
- 每个数据量、接口、并发组合 30 次请求；p99 近似取样本最大值，样本数不足以评估稳定长尾分布。
- 首次请求已排除在下面的 30 次统计之外；造数已预热数据库，first_request_ms 不等于系统冷缓存。
- 与其他回归检查共享主机资源；并发数指客户端在途请求，数据库池默认最大 8。
- CPU 秒与 peak RSS 是 Python 探针进程指标，不包含 PostgreSQL、浏览器和其他任务，不能当作全机资源指标。

## 请求结果

|媒体数|接口/查询|并发|p50 ms|p95 ms|p99 ms|请求/秒|非200/30|
|---:|---|---:|---:|---:|---:|---:|---:|
|10000|`/api/v1/videos?limit=24`|1|21.41|37.69|40.05|44.22|0|
|10000|`/api/v1/videos?limit=24`|5|104.55|537.25|550.77|31.38|0|
|10000|`/api/v1/videos?limit=24`|10|279.36|394.71|549.42|32.91|0|
|10000|`/api/v1/videos?limit=24&offset=9976`|1|552.93|2509.1|2840.14|1.13|0|
|10000|`/api/v1/videos?limit=24&offset=9976`|5|803.7|4282.55|4358.32|3.1|0|
|10000|`/api/v1/videos?limit=24&offset=9976`|10|4998.58|13091.13|14305.7|1.54|0|
|10000|`/api/v1/home/feed?channel=recommended&limit=24`|1|119.29|314.99|430.75|6.88|0|
|10000|`/api/v1/home/feed?channel=recommended&limit=24`|5|184.16|415.94|453.43|23.29|0|
|10000|`/api/v1/home/feed?channel=recommended&limit=24`|10|423.55|630.63|639.63|20.51|0|
|10000|`/api/v1/home/feed?channel=latest&limit=24`|1|48.5|183.39|397.78|13.22|0|
|10000|`/api/v1/home/feed?channel=latest&limit=24`|5|163.45|611.39|634.95|20.32|0|
|10000|`/api/v1/home/feed?channel=latest&limit=24`|10|373.29|611.16|637.06|23.81|0|
|10000|`/api/v1/videos?limit=24&q=Audit`|1|23.9|68.73|69.54|33.17|0|
|10000|`/api/v1/videos?limit=24&q=Audit`|5|72.3|321.76|371.14|40.44|0|
|10000|`/api/v1/videos?limit=24&q=Audit`|10|306.5|489.61|496.17|32.25|0|
|100000|`/api/v1/videos?limit=24`|1|31.94|182.67|274.11|20.62|0|
|100000|`/api/v1/videos?limit=24`|5|130.73|590.99|598.43|23.51|0|
|100000|`/api/v1/videos?limit=24`|10|249.87|353.62|430.63|34.73|0|
|100000|`/api/v1/videos?limit=24&offset=99976`|1|6516.75|9582.12|10033.0|0.15|0|
|100000|`/api/v1/videos?limit=24&offset=99976`|5|17356.87|23143.05|23816.43|0.27|0|
|100000|`/api/v1/videos?limit=24&offset=99976`|10|15946.42|44465.91|45587.14|0.5|10|
|100000|`/api/v1/home/feed?channel=recommended&limit=24`|1|403.79|607.23|610.65|2.3|0|
|100000|`/api/v1/home/feed?channel=recommended&limit=24`|5|1408.48|2013.76|2280.91|3.45|0|
|100000|`/api/v1/home/feed?channel=recommended&limit=24`|10|3656.65|5884.27|7444.34|2.46|0|
|100000|`/api/v1/home/feed?channel=latest&limit=24`|1|192.29|347.59|458.72|4.68|0|
|100000|`/api/v1/home/feed?channel=latest&limit=24`|5|540.11|825.42|858.19|8.67|0|
|100000|`/api/v1/home/feed?channel=latest&limit=24`|10|945.36|1654.31|1803.76|8.48|0|
|100000|`/api/v1/videos?limit=24&q=Audit`|1|15.87|38.51|45.47|51.47|0|
|100000|`/api/v1/videos?limit=24&q=Audit`|5|112.64|239.25|251.2|38.15|0|
|100000|`/api/v1/videos?limit=24&q=Audit`|10|186.91|327.12|329.95|35.53|0|

## 根因证据与解释

- 深分页查询返回 24 行，却对十万行执行展示数据相关子查询。`catalog-explain.json` 显示 frames、video_covers、video_state 等节点 Actual Loops=100000；shared hit blocks=1006157，shared read blocks=0。单次 EXPLAIN ANALYZE 总执行时间 20433.841 ms。
- 这说明瓶颈不仅是磁盘冷读。先限定本页 ID 再取展示字段应优先于扩大缓存或连接池；游标分页可以进一步消除深 OFFSET 的线性跳过。
- 推荐流 `md5(v.id || seed)` 排序需要按请求种子计算。十万条 10 并发 p95 为 5884.27 ms；建议后续比较缓存候选集/预计算排序，同时保持分页稳定和多样性。
- 十万条末页 10 并发的 10 次错误只记录了“非200”，没有保存逐次状态和响应体；连接占用与池等待是待核实原因，不能当成已确认的唯一根因。
- 一万条所有组合均为 200。十万条除深分页 10 并发外其余组合均为 200。

## 没有覆盖的性能场景

真实向量/全文语料检索、真实媒体 Range/HLS 吞吐、AI 推理、上传扫描同时运行、NAS CPU/磁盘压力、长时间连接泄漏，以及真正冷启动/冷缓存仍需专项测试。现有自动测试对其中一些逻辑有覆盖，但不替代实测。

## 复现

使用 `probe.py`，只连接绑定回环地址的专用 PostgreSQL 容器。它创建 `imagefind_audit_perf`、写入合成记录；禁止将 `IMAGEFIND_AUDIT_DSN` 指向生产服务器。示例：

```sh
docker run -d --rm --name imagefind-audit-local -e POSTGRES_PASSWORD=audit-isolated-only -p 127.0.0.1:55439:5432 pgvector/pgvector:pg16
PYTHONPATH=backend IMAGEFIND_AUDIT_DSN=postgresql://postgres:audit-isolated-only@127.0.0.1:55439/postgres .release-venv/bin/python docs/audit-20261023/probe.py
```

完整依次跑两种规模的脚本已改为分批造数，以避免单次 INSERT 超时。本次保存的 10k 与 100k 数据分两次执行；100k 结果文件为 `probe-100k-results.json`。再次复现应从空白隔离容器开始，避免旧记录污染数据量。`explain.py` 在合成数据库存在时抓取实际查询执行计划。

本轮真实 AI 未运行；这些响应时间不能用于宣传 AI 搜索速度。
