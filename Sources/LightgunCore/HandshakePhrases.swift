// The two fixed phrases of the gun's handshake, the same in every Sinden driver.
//
// Copied from src/protocol/auth.rs of https://github.com/schlarpc/sindenrs
// (commit 9c287a7c16612712382521c872d8eacba3874e29) under the MIT License:
//
// Copyright (c) 2026 Chaz Schlarp
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import SindenGun

public enum HandshakePhrases {
    public static let gun = Array("SindenLightgun364294735243894HaveANiceDay".utf8)
    public static let host = Array("60341663085532170074617363215964".utf8)

    /// Hands the phrases to the C code, once.
    static let install: Void = { sg_set_phrases(gun, gun.count, host, host.count) }()
}
