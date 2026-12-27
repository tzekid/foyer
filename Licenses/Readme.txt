Foyer plays video using AetherEngine 7.87.0.
On 25 December 2026 Foyer changed HLSLocalServer.swift to restrict video playback
to 127.0.0.1. Tools/prepare reproduces the modification and the exact source.
https://github.com/superuser404notfound/AetherEngine/tree/7.87.0
LGPL version 3 with an Apple Store / DRM exception. See AetherEngine.txt and GPL-3.0.txt.

FFmpeg, libavcodec, libavformat, libavutil, libswscale, libswresample, libavfilter, dav1d, libzvbi and zimg are linked as dynamic libraries from FFmpegBuild 4.4.0. Their original notices accompany this file.
https://github.com/superuser404notfound/FFmpegBuild/tree/4.4.0
https://github.com/superuser404notfound/FFmpegBuild/tree/4.4.0/LICENSES

LibDovi 2.3.0 packages the Dolby Vision library from dovi_tool, libdovi 3.4.0, under the MIT license. See dovi_tool.txt and LibDovi.txt.
https://github.com/superuser404notfound/LibDovi/tree/2.3.0
https://github.com/quietvoid/dovi_tool/tree/d1abe0e27ff2c7ab3339614d06db9f8a058af6b2/dolby_vision

The engine includes Anime4K kernels by bloc97 and film grain code derived from dav1d. See Anime4K.txt and AV1-grain.txt. EWA Lanczos components are copyright (c) 2026 Michael Connelly.

The product source and Xcode package pin file are available at https://github.com/tzekid/foyer. To use a modified dependency, open the project in Xcode, add a local package with the same identity, and rebuild. The licenses of the components apply independently.
