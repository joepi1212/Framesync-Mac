"""Run with Python 3 and Zig 0.13 on PATH. The resulting HTML works fully offline."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess,base64
root=Path(__file__).resolve().parent
with TemporaryDirectory() as work:
    wasm=Path(work)/'sim.wasm'
    exports=['reset','configure','ref','plug','skip','advance','value']
    subprocess.run(['zig','cc','-target','wasm32-freestanding','-O2','-nostdlib','-fno-builtin','-Wl,--no-entry',
                    *['-Wl,--export='+x for x in exports],str(root/'sim.c'),'-o',str(wasm)],check=True)
    html=(root/'template.html').read_text(encoding='utf-8').replace('WASM_B64',base64.b64encode(wasm.read_bytes()).decode())
    (root.parent/'FrameSync-Lab-v0.2.html').write_text(html,encoding='utf-8')
