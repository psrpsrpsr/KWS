"""Use the packaged DOCX rasterizer with Windows Word for PDF conversion.

The primary-runtime bundle on Windows has no bundled LibreOffice. This adapter
keeps the packaged render_docx.py rasterization and bundled Poppler, and replaces
only its PDF conversion with a hidden Word COM instance. It never uses desktop
LibreOffice and does not modify the source DOCX or any user-open documents.
"""
import argparse
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('input', type=Path)
    parser.add_argument('--output-dir', required=True, type=Path)
    parser.add_argument('--renderer', required=True, type=Path)
    parser.add_argument('--dpi', type=int, default=145)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    temp_root = args.output_dir.resolve() / 'renderer_temp'
    temp_root.mkdir(exist_ok=True)
    tempfile.tempdir = str(temp_root)
    deps = Path(sys.executable).resolve().parents[1]
    poppler = deps / 'native/poppler/Library/bin'
    assert poppler.is_dir(), 'Use the bundled workspace Python'
    os.environ['PATH'] = str(poppler)+os.pathsep+os.environ.get('PATH', '')
    spec = importlib.util.spec_from_file_location('packaged_render_docx', args.renderer)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    def word_pdf(doc_path, user_profile, convert_tmp_dir, stem, verbose=False):
        target = Path(convert_tmp_dir) / (stem+'.pdf')
        # Environment variables carry paths without command string interpolation.
        env = os.environ.copy()
        env['KWS_DOCX_RENDER_SOURCE'] = str(Path(doc_path).resolve())
        env['KWS_DOCX_RENDER_PDF'] = str(target.resolve())
        script = r'''
$ErrorActionPreference = 'Stop'
$kwsWord = $null
$kwsDoc = $null
try {
    $kwsWord = New-Object -ComObject Word.Application
    $kwsWord.Visible = $false
    $kwsWord.DisplayAlerts = 0
    $kwsDoc = $kwsWord.Documents.Open($env:KWS_DOCX_RENDER_SOURCE, $false, $true, $false)
    $kwsDoc.Repaginate()
    $kwsDoc.ExportAsFixedFormat($env:KWS_DOCX_RENDER_PDF, 17)
} finally {
    if ($null -ne $kwsDoc) {
        $kwsDoc.Close(0)
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($kwsDoc)
    }
    if ($null -ne $kwsWord) {
        if ($kwsWord.Documents.Count -eq 0) { $kwsWord.Quit() }
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($kwsWord)
    }
}
'''
        proc = subprocess.run(['powershell.exe', '-NoProfile', '-NonInteractive', '-Command', script],
                              env=env, capture_output=True, text=True, timeout=55)
        if proc.returncode or not target.is_file():
            raise RuntimeError(f'Word PDF export failed: {proc.returncode}\n{proc.stdout}\n{proc.stderr}')
        return str(target), 'Windows Word COM PDF conversion; source opened read-only'

    module.convert_to_pdf = word_pdf
    paths = module.rasterize(str(args.input.resolve()), str(args.output_dir.resolve()), args.dpi, True, True)
    print(f'Packaged render_docx.py rasterize: {len(paths)} pages; Word PDF export; bundled Poppler')


if __name__ == '__main__':
    main()
