# Third-party code

The files in `codesign/` (and the ideas in `LCMachOLite.*`) come from **LiveContainer**
(https://github.com/LiveContainer/LiveContainer), licensed under the **GNU AGPL-3.0**
(see `LICENSE-AGPL-3.0.txt`). `PKCS12Parser.swift` / `PKCS12Crypto.swift` are adapted from CodeSignKit by Magesh K
(AGPL-3.0), via LiveContainer. `TestJITLess.m` is LiveContainer's test library.

Used here for personal sideloading. If this app is ever shared with other people, the AGPL requires offering them the
complete source of the app, including these files.

`SecCodeSigner.h`, `SecStaticCode.h`, `CSCommon.h`: Apple Open Source headers (Apple Public Source License 2.0) declaring Security.framework signing calls.
