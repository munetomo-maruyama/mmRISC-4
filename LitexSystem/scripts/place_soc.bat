@echo off
REM Other placements of the SoC already synthesized (place_soc.tcl), on the Windows VM.
REM Run it in LitexSystem\build\gateware; the summary is place\summary.txt.
call vivado -mode batch -source place_soc.tcl -log vivado_place.log -journal vivado_place.jou
if errorlevel 1 (
    echo No bitstream: see place\summary.txt and vivado_place.log
    exit /b 1
)
echo Finished. Bitstream: digilent_nexys_video.bit
