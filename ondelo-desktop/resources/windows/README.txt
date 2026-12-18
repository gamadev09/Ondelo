Place Windows binaries here to bundle them into the Sonora .exe / .msi package:
- ffmpeg.exe
- mpv.exe (plus any required DLLs alongside it, if not statically linked)

Compose Desktop automatically packages everything in this directory into
`compose.application.resources.dir` for Windows builds.
