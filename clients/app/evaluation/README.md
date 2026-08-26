# ProofOps 可重复实验环境

该目录提供只绑定 `127.0.0.1` 的三节点 SSH 实验室，不连接真实生产服务器。

```bash
cd clients/app
./evaluation/run_lab.sh
```

脚本会：

1. 启动 `web-1 / api-1 / db-1` 三个独立 OpenSSH 节点；
2. 等待健康检查；
3. 运行真实三节点并行探测；
4. 运行配置哈希、原子替换、加密快照与补偿恢复；
5. 无论成功失败都执行 `docker compose down --volumes --remove-orphans`。

账号密码仅用于本机隔离实验：`lowen / lowenssh-lab-password`。不得复用到任何真实服务器。

离线 30 场景基准：

```bash
dart run tool/proofops_evaluate.dart
```

结果写入 `evaluation/proofops-evaluation.json`。该基准只证明固定受控场景，不代表任意生产故障上的普适性能。
