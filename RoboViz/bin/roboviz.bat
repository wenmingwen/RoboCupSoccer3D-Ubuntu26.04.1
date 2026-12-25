@echo off
set prev=%cd%
cd /D "%~dp0"

"C:\Program Files\Java\jdk-17.0.21.1\bin\java" --add-exports=java.desktop/sun.awt=ALL-UNNAMED -jar RoboViz.jar %*

cd %prev%
