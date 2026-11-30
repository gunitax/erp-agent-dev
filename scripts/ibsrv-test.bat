@echo off
rem ============================================================
rem Autonomous server (ibsrv) for the TEST infobase erp_test
rem File base:  Q:\projects\vvp\temp_bases\erp_test
rem Cluster (client connections): port 1551, base name erp_test
rem HTTP gate: port 1645 (unused by pipeline, reserved)
rem NOTE: erp_we ibsrv occupies 1541 / 1545 / 1560:1591 - ports here differ.
rem ============================================================

"C:\Program Files\1cv8\8.3.27.2074\bin\ibsrv.exe" ^
  --data="Q:\projects\vvp\temp_bases\ibsrv-data-test" ^
  --name=erp_test ^
  --db-path="Q:\projects\vvp\temp_bases\erp_test" ^
  --port=1645 ^
  --address=any ^
  --direct-regport=1551 ^
  --direct-range=1660:1691 ^
  --monitor-port=1655 ^
  --schedule-jobs=deny
