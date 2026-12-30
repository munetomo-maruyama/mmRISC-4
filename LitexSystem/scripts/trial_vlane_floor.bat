@echo off
REM The second step of trial_vlane.sh: the lanes kept in regions (trial_vlane_floor.tcl), on the Windows VM.
REM Run it in LitexSystem\build\trial_vlane<N> after build_nexys_video.bat there. Results: floor\
call vivado -mode batch -source trial_vlane_floor.tcl -log vivado_floor.log -journal vivado_floor.jou
if errorlevel 1 (
    echo Vivado failed: see vivado_floor.log
    exit /b 1
)
echo Finished. Results: floor\
