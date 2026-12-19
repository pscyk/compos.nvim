#!/bin/sh
# Exercise the shipped WebKit helper with a disposable, fully synthetic page.
set -eu
[ "$(uname -s)" = Darwin ] || exit 0
umask 077
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d /tmp/compos-html.XXXXXXXX)
trap 'rm -r "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
export TMPDIR="$work"
xcrun swiftc -O -warnings-as-errors "$root/lua/compos/support/html-preview.swift" -o preview
/usr/bin/python3 -I -B - <<'PY'
import base64, pathlib, select, socket, struct, subprocess

def run(body, width=900, height=1100, page=1, bg=None):
    cmd = ['./preview', str(width), str(height), str(page)]
    if bg is not None:
        cmd.append(bg)
    return subprocess.run(cmd, input=body, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=12)

for body in (b'', b'\xff', b'\0', b'a' * (2 * 1024 * 1024 + 1)):
    assert run(body).returncode == 2
for dims in ((0, 100, 1), (4097, 10, 1), (4096, 4096, 1), (50, 50, 0), (50, 50, 513)):
    assert run(b'<p>Text</p>', *dims).returncode == 2
for bad_bg in ('', '10171c', '#fff', '#10171g', '#+10171', '#10171c00', '# 10171', '#10171\n'):
    assert run(b'<p>Text</p>', bg=bad_bg).returncode == 2, repr(bad_bg)
assert subprocess.run(['./preview', '100', '100', '1', '#10171c', 'extra'], input=b'<p>x</p>',
                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=12).returncode == 2

# Both images contain magenta. The file URL must leave the red background visible.
image = subprocess.check_output(['magick', '-size', '8x8', 'xc:magenta', 'png:-'])
local = pathlib.Path('test.png').resolve()
local.write_bytes(image)
inline = 'data:image/png;base64,' + base64.b64encode(image).decode()
with socket.socket() as listener:
    listener.bind(('127.0.0.1', 0))
    listener.listen(16)
    url = 'http://127.0.0.1:' + str(listener.getsockname()[1])
    body = f"""<!doctype html><html><head>
      <link rel="preconnect" href="{url}">
      <link rel="preload" href="{url}/asset" as="image">
      <link rel="stylesheet" href="{url}/stylesheet">
      <meta http-equiv="refresh" content="0;url={url}/jump">
      <style>
        @import url('{url}/import');
        body {{ margin: 0; background-image: url("{url}/bg") }}
        section {{ height: 100vh; display: grid; grid-template-columns: 50% 50%; background: red }}
        div {{ background-size: cover }}
      </style></head><body>
      <section><div style="background-image: url('{inline}')"></div>
               <div style="background-image: url('{local.as_uri()}')"></div></section>
      <section style="background: blue">Second page</section>
      <section style="background: lime; height: 75vh">Third page</section>
      <script>document.body.style.display='none'</script>
      <script src="{url}/script"></script>
      <img hidden src="{url}/photo"><iframe hidden src="{url}/frame"></iframe>
    </body></html>""".encode()
    for page, expected in ((1, 'ff00ffff0000'), (2, '0000ff0000ff'), (3, '00ff0000ff00'), (4, '00ff0000ff00')):
        result = run(body, page=page)
        assert not select.select([listener], [], [], 0)[0], 'WebKit attempted an external connection'
        assert result.returncode == 0 and result.stderr == b'3\n', (page, result.returncode, result.stderr)
        png = result.stdout
        assert png.startswith(b'\x89PNG\r\n\x1a\n') and struct.unpack('>II', png[16:24]) == (900, 1100)
        samples = subprocess.check_output(['magick', 'png:-', '-sample', '2x1!', '-depth', '8', 'rgb:-'], input=png)
        assert samples.hex() == expected, (page, samples.hex())
# Viewport 14 spans WebKit's 14,400-point PDF sheet break. Both sides
# must show the intended CSS background with no missing strip of content.
tall = b'<style>body{margin:0}section{height:100vh;background:red}section:nth-child(14){background:lime}</style>'
result = run(tall + b'<section></section>' * 23, page=14)
assert result.returncode == 0 and result.stderr == b'23\n'
samples = subprocess.check_output(['magick', 'png:-', '-sample', '1x11!', '-depth', '8', 'rgb:-'], input=result.stdout)
assert samples.hex() == '00ff00' * 11, samples.hex()

# Optional 5th #RRGGBB arg fills dark trailing page space instead of white.
# 4-arg invocation remains white for backwards compatibility.
short = b'<style>html,body{margin:0}div{height:25vh;background:#ff0000}</style><div></div>'
res_white = run(short, width=200, height=200, page=1)
assert res_white.returncode == 0 and res_white.stderr == b'1\n'
w_samples = subprocess.check_output(['magick', 'png:-', '-sample', '1x4!', '-depth', '8', 'rgb:-'],
                                    input=res_white.stdout)
assert w_samples.hex() == 'ff0000' + 'ffffff' * 3, w_samples.hex()

res_dark = run(short, width=200, height=200, page=1, bg='#10171c')
assert res_dark.returncode == 0 and res_dark.stderr == b'1\n'
d_samples = subprocess.check_output(['magick', 'png:-', '-sample', '1x4!', '-depth', '8', 'rgb:-'],
                                    input=res_dark.stdout)
assert d_samples.hex() == 'ff0000' + '10171c' * 3, d_samples.hex()

short_multi = b'<style>html,body{margin:0}section{height:100vh;background:#00ff00}section.tail{height:30vh;background:#0000ff}</style><section></section><section class="tail"></section>'
res_p2 = run(short_multi, width=200, height=200, page=2, bg='#10171c')
assert res_p2.returncode == 0 and res_p2.stderr == b'2\n'
p2_samples = subprocess.check_output(['magick', 'png:-', '-sample', '1x4!', '-depth', '8', 'rgb:-'],
                                     input=res_p2.stdout)
assert p2_samples.hex() == '0000ff' + '10171c' * 3, p2_samples.hex()

# 4-arg multi-page trailing void remains white for backwards compatibility.
res_p2_w = run(short_multi, width=200, height=200, page=2)
assert res_p2_w.returncode == 0 and res_p2_w.stderr == b'2\n'
p2w_samples = subprocess.check_output(['magick', 'png:-', '-sample', '1x4!', '-depth', '8', 'rgb:-'],
                                      input=res_p2_w.stdout)
assert p2w_samples.hex() == '0000ff' + 'ffffff' * 3, p2w_samples.hex()

print('HTML preview passed viewport, CSS, image, script, network, navigation, bg-fill and bounds checks.')
PY
