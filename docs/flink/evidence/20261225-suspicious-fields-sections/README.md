# 证据目录：可疑车辆列表字段修复与多路段多场景生成（2026-12-25）

详细报告见 `docs/flink/47-可疑车辆列表字段映射与多路段多场景数据生成验证-20261225.md`。

## 复现顺序（WSL `openEuler-24.03-LTS-SP4` 内执行）

1. Windows 离线 Maven 构建三个 jar（JDK 21，命令见报告 §4.1）。
2. 部署与模拟器 produce（脚本内已含健康检查与备份）：
   ```bash
   bash /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-suspicious-fields-sections/scripts/deploy_and_produce.sh
   ```
3. 部署后端并跑完整 API→Redis→backend 落库链路（脚本自动备份并恢复 Redis `sys_config:syncSuspiciousCar_time`）：
   ```bash
   bash /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-realtime-suspicious-chain/scripts/wsl_deploy_backend_only.sh
   python3 /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-suspicious-fields-sections/scripts/run_api_chain_and_sync.py
   ```
4. 存量窗口数据修复（已执行过会命中备份表存在保护，不会覆盖原始备份）：
   ```bash
   python3 /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-suspicious-fields-sections/scripts/repair_legacy_475.py
   python3 /mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-suspicious-fields-sections/scripts/repair_remaining_old.py
   ```
   如需回滚到修复前，参考报告 §5.3 的备份表。
5. 接口与 UI 验证：
   ```bash
   python3 .../scripts/verify_suspicious_list.py          # WSL 内
   node .../scripts/ui_verify_suspicious_fields.js        # Windows Git Bash（调用本机 Chrome + pw-tools）
   ```

注意：用户 URL 中 `applyTime2=2026-12-25 00:00:00` 只匹配 `in_time <= 2026-12-25 00:00:00`，今天白天实时链路产生的行需把 `applyTime2` 放宽到 `2026-12-26 00:00:00` 才能在列表中看到。
