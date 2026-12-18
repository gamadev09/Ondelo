# Ondelo PS3 Receiver

Ultra-lightweight Pure OLED (`#000000`) Ondelo receiver built in pure ES5 JavaScript (`XMLHttpRequest`, zero frameworks, zero blur) so it runs smoothly inside the PlayStation 3's 256 MB RAM limit — **with zero changes required to Ondelo Android or Desktop**.

## Default Name
Announces itself as **`PS3`** automatically in Ondelo's Cast / Output menu (editable on screen).

## How to Use on PS3

### Option A — Host from your PC (easiest)
1. Run `.\ps3\serve.ps1` in PowerShell (as Administrator so Windows allows LAN connections on port `8080`).
2. Open the PS3 Internet Browser and navigate to `http://<your-pc-ip>:8080/`.
3. Open **Ondelo** on your Android phone or Desktop, tap **Cast / Output**, and select **`PS3`**.

### Option B — Local file on PS3 (HEN / CFW)
Copy `ps3/index.html` to `/dev_hdd0/ondelo/index.html` and open `file:///dev_hdd0/ondelo/index.html` in the PS3 browser (or webMAN MOD).
