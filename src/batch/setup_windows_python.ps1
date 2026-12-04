# Set up, once per Windows computer, the Python environment used by 'cnn'
# fitting (AutoDS3D networks). In PowerShell (no administrator rights needed):
#
#     powershell -ExecutionPolicy Bypass -File "L:\global mfiles\STORManalysis\batch\setup_windows_python.ps1"
#
# Installs miniforge and a Python 3.12 environment with PyTorch (CUDA 12.1; it
# also runs on computers without an NVIDIA GPU, on the CPU) and the packages
# cnn_fit.py and model training need, in
#     %LOCALAPPDATA%\autods3d-python      (e.g. C:\Users\<you>\AppData\Local\autods3d-python)
# on this computer's own disk (loading PyTorch from the network drive would be
# slow). About 5 GB; ~10-20 minutes. The lab code (cnn_setup) uses this Python
# by default on Windows. Running it again only checks/updates the packages.
#
# Optional argument: another install folder (no spaces).
param([string]$Prefix = "$env:LOCALAPPDATA\autods3d-python")
$ErrorActionPreference = 'Stop'
$Env = Join-Path $Prefix 'envs\autods3d'
$Py = Join-Path $Env 'python.exe'

if (-not (Test-Path (Join-Path $Prefix 'Scripts\conda.exe'))) {
    Write-Host "== installing miniforge in $Prefix"
    $Installer = Join-Path $env:TEMP 'Miniforge3-Windows-x86_64.exe'
    Invoke-WebRequest -Uri 'https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Windows-x86_64.exe' -OutFile $Installer
    Start-Process -FilePath $Installer -Wait -ArgumentList '/InstallationType=JustMe', '/RegisterPython=0', '/AddToPath=0', '/S', "/D=$Prefix"
    Remove-Item $Installer
}
if (-not (Test-Path $Py)) {
    Write-Host "== creating the Python 3.12 environment $Env"
    & (Join-Path $Prefix 'Scripts\conda.exe') create -y -p $Env python=3.12
    if ($LASTEXITCODE -ne 0) { throw 'conda create failed' }
}

# Use only this environment: not the user's own packages or PYTHONPATH.
$env:PYTHONNOUSERSITE = '1'
Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
function Invoke-Py { & $Py -s -E @args; if ($LASTEXITCODE -ne 0) { throw "python $args failed" } }

Write-Host '== installing packages (as on Great Lakes, Dec 2026)'
Invoke-Py -m pip install --upgrade pip
Invoke-Py -m pip install torch==2.5.1 --index-url https://download.pytorch.org/whl/cu121
Invoke-Py -m pip install numpy==1.26.4 scipy==1.14.1 scikit-learn==1.5.2 tifffile==2024.2.12 matplotlib==3.9.2 scikit-image==0.24.0 tqdm==4.66.5 pandas==2.2.3

Write-Host '== checking'
Invoke-Py -c "import torch, numpy, scipy, sklearn, tifffile, matplotlib, skimage, tqdm, pandas; print('torch', torch.__version__, '| CUDA available:', torch.cuda.is_available(), '|', torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'CPU only')"
Write-Host ''
Write-Host "Done. Python for 'cnn' fitting: $Py"
Write-Host "In MATLAB, cnn_setup() shows it (the default when no other Python is set)."
