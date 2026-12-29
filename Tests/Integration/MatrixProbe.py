"""Run only from bench-perf.sh after it verifies the disposable emulator."""
import plistlib
import re
import struct
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

adb, port, console, samples, boot_log = sys.argv[1:]
target = [adb, '-H', '127.0.0.1', '-P', port, '-s', 'emulator-' + console]


def shell(command):
    return subprocess.check_output(target + ['shell', command], timeout=25).decode().strip()


def check_screen(package):
    for _ in range(3):
        focus = shell('dumpsys window | grep mCurrentFocus')
        if ' ' + package + '/' not in focus:
            raise RuntimeError('Unexpected focus, expected ' + package)
        raw = subprocess.check_output(target + ['exec-out', 'screencap'], timeout=10)
        w, h, fmt = struct.unpack_from('<III', raw)
        if fmt not in (1, 2) or len(raw) - 4*w*h not in (12, 16):
            raise RuntimeError('Unexpected screencap format')
        pixels = memoryview(raw)[-4*w*h:]
        # Ignore system bars and alpha; a solid black image also has opaque pixels.
        colors = {bytes(pixels[i:i+3]) for y in range(h//10, 9*h//10, 13)
                  for i in range(y*w*4, (y+1)*w*4, 4*13)}
        if len(colors) < 16:
            raise RuntimeError('Blank or nearly uniform ' + package)
        time.sleep(0.35)
    print(package, 'focused, 3 nonblank frames')


def wait_node(predicate):
    for _ in range(6):
        xml = shell('rm -f /data/local/tmp/nyx.xml; uiautomator dump /data/local/tmp/nyx.xml >/dev/null; '
                    'if test -s /data/local/tmp/nyx.xml; then cat /data/local/tmp/nyx.xml; fi')
        if not xml:
            time.sleep(1)
            continue
        for node in ET.fromstring(xml).iter('node'):
            if predicate(node):
                return node
        time.sleep(1)
    check_errors()
    raise RuntimeError('Expected sign-in UI not found: ' + shell('dumpsys window | grep mCurrentFocus'))


def log_errors(log):
    pattern = re.compile('EGL_BAD_|failed to choose EGL|EGLConfig.*fail|FATAL EXCEPTION|Internal Vulkan error|GL error: HIGH', re.I)
    return [line for line in log.splitlines() if pattern.search(line)]


def check_errors():
    log = subprocess.check_output(target + ['logcat', '-d', '-b', 'main', '-b', 'crash', '*:W'], timeout=25)
    errors = [line for line in log_errors(log.decode(errors='replace')) if line not in boot_errors]
    if errors:
        raise RuntimeError('Post-boot EGL/crash errors: ' + '\n'.join(errors)[:700])


boot_errors = log_errors(Path(boot_log).read_text(errors='replace'))
if boot_errors:
    print('Boot EGL/crash errors:', '\n'.join(boot_errors)[:700])
gpu = []
for _ in range(int(samples)):
    devices = plistlib.loads(subprocess.check_output(['ioreg', '-r', '-c', 'IOAccelerator', '-a']))
    gpu.extend(d['PerformanceStatistics']['Device Utilization %'] for d in devices
               if 'Device Utilization %' in d.get('PerformanceStatistics', {}))
    time.sleep(1)
print('System GPU (idle):', f'{sum(gpu)/len(gpu):.1f}%' if gpu else 'unavailable')
check_screen('com.nyx.launcher')
shell('am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.android.vending')
button = wait_node(lambda n: n.get('text', '').lower() in ('sign in', '登入'))
check_screen('com.android.vending')
x1, y1, x2, y2 = map(int, re.findall(r'\d+', button.get('bounds')))
shell(f'input tap {(x1+x2)//2} {(y1+y2)//2}')
# Stop at the account field. Never supply credentials or proceed through sign-in.
wait_node(lambda n: n.get('class') == 'android.widget.EditText' and
          re.search('email|phone|電子郵件|電話', str(n.attrib), re.I))
check_screen('com.google.android.gms')
check_errors()
print('Account field visible; no matched post-boot EGL/crash errors')
if boot_errors:
    sys.exit('Failed due to boot EGL/crash errors')
