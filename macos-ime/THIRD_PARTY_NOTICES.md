# Third-Party Notices

SushI bundles or derives the following third-party works. When distributing
SushI or its built application, include this file, `LICENSE`, and
`Resources/Usage/LICENSE` (also installed as `usage_dict_LICENSE`) with it.

## Mozc

Source code and data in `macos-ime/` are derived from Mozc
(https://github.com/google/mozc), Copyright Google Inc., licensed under the
BSD 3-Clause License. See `LICENSE`. This includes the ported converter code
and the data compiled into `dictionary.mzd`, `user_pos.tsv`, `zero_query.tsv`
and `zero_query_number.tsv`, as well as the preedit tables, symbol data,
single-kanji data, variant data, collocation data and other Mozc data
files.

The Mozc name is from Mozc; the BSD license does not grant trademark rights.
The SushI app icon and menu icons are original artwork.

## Nagamochi runtime (optional)

When `macos-ime/build/nagamochi` is staged during the build, SushI bundles a
local llama-server runtime and the nagamochi model as `Resources/Nagamochi`.
They are not part of the SushI repository and are used only when present.

- **llama.cpp** (https://github.com/ggml-org/llama.cpp), v0.7.0 commit
  `620d2225cc436ab0b001e3200e590e3b286ef9ab`, with the
  `gpt2-small-japanese-char` tokenizer patch: MIT License.
- **nagamochi v1 Stage 2** (`Miwa-Keita/nagamochi-v1-stage2-gguf`, revision
  `f8c94fb3efe4915b21dddf8bdeafd3a27682d8d4`, `model-Q5_K_M.gguf`), model
  weights by Miwa-Keita: Apache License 2.0.
- The embedded tokenizer is the Japanese character-level GPT-2 Small tokenizer
  from Kyoto University NLP group (`ku-nlp/gpt2-small-japanese-char`), released
  under Creative Commons Attribution-ShareAlike 4.0 International.

The full notices and license texts are in `Resources/Nagamochi/Licenses/` and
are copied into the app bundle together with the runtime.

## Mitsume scorer (optional)

The Swift scorer in `Sources/SushI/Mitsume/` is derived from
[mitsume-engine](https://github.com/sizumita/mitsume-engine), licensed under
the Apache License 2.0. When the optional model files are staged, they come
from `sizumita/mitsume-v1-nano` revision
`5a215cb9b37b307a8c61a879e15b4e9a82296b9a`, also Apache License 2.0. See
`Resources/Mitsume/Licenses/NOTICE.md` and `Apache-2.0.txt` for details.

## Dictionary data (IPAdic / NAIST / ICOT / Okinawa Dictionary)

`dictionary.mzd` is built from `src/data/dictionary_oss/dictionary*.txt` and
contains dictionary entries from IPAdic and the Okinawa Dictionary. The
following notices apply.

Files: src/data/dictionary*

Copyright 2000, 2001, 2002, 2003 Nara Institute of Science
and Technology.  All Rights Reserved.

Use, reproduction, and distribution of this software is permitted.
Any copy of this software, whether in its original form or modified,
must include both the above copyright notice and the following
paragraphs.

Nara Institute of Science and Technology (NAIST),
the copyright holders, disclaims all warranties with regard to this
software, including all implied warranties of merchantability and
fitness, in no event shall NAIST be liable for
any special, indirect or consequential damages or any damages
whatsoever resulting from loss of use, data or profits, whether in an
action of contract, negligence or other tortuous action, arising out
of or in connection with the use or performance of this software.

A large portion of the dictionary entries
originate from ICOT Free Software.  The following conditions for ICOT
Free Software applies to the current dictionary as well.

Each User may also freely distribute the Program, whether in its
original form or modified, to any third party or parties, PROVIDED
that the provisions of Section 3 ("NO WARRANTY") will ALWAYS appear
on, or be attached to, the Program, which is distributed substantially
in the same form as set out herein and that such intended
distribution, if actually made, will neither violate or otherwise
contravene any of the laws and regulations of the countries having
jurisdiction over the User or the intended distribution itself.

NO WARRANTY

The program was produced on an experimental basis in the course of the
research and development conducted during the project and is provided
to users as so produced on an experimental basis.  Accordingly, the
program is provided without any warranty whatsoever, whether express,
implied, statutory or otherwise.  The term "warranty" used herein
includes, but is not limited to, any warranty of the quality,
performance, merchantability and fitness for a particular purpose of
the program and the nonexistence of any infringement or violation of
any right of any third party.

Each user of the program will agree and understand, and be deemed to
have agreed and understood, that there is no warranty whatsoever for
the program and, accordingly, the entire risk arising from or
otherwise connected with the program is assumed by the user.

Therefore, neither ICOT, the copyright holder, or any other
organization that participated in or was otherwise related to the
development of the program and their respective officials, directors,
officers and other employees shall be held liable for any and all
damages, including, without limitation, general, special, incidental
and consequential damages, arising out of or otherwise in connection
with the use or inability to use the program or any product, material
or result produced or otherwise obtained by using the program,
regardless of whether they have been advised of, or otherwise had
knowledge of, the possibility of such damages at any time during the
project or thereafter.  Each user will be deemed to have agreed to the
foregoing by his or her commencement of use of the program.  The term
"use" as used herein includes, but is not limited to, the use,
modification, copying and distribution of the program and the
production of secondary products from the program.

In the case where the program, whether in its original form or
modified, was distributed or delivered to or received by a user from
any person, organization or entity other than ICOT, unless it makes or
grants independently of ICOT any specific warranty to the user in
writing, such person, organization or entity, will also be exempted
from and not be held liable to the user for any such damages as noted
above as far as the program is concerned.

---

Files: src/data/dictionary*

Public Domain Dataです。使用・変更・配布に関しては一切の制限をつけません。
商品などに組み込むことも自由に行なってください。すでにいくつかの辞書には沖縄辞書が採用されています。
勝手ながら、沖縄辞書に寄贈された辞書も in the Public Domain' 扱いとさせていただきます。

## Japanese Usage Dictionary

`Resources/Usage/usage_dict.txt` is from the Japanese Usage Dictionary
(https://github.com/hiroyuki-komatsu/japanese-usage-dictionary), licensed under
the following BSD-style license. The same text is in
`Resources/Usage/LICENSE`.

```
Copyright (c) 2011, Hiroyuki Komatsu, Shoji Ogura, Tsuyoshi Horo
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are
permitted provided that the following conditions are met:

 * Redistributions of source code must retain the above
   copyright notice, this list of conditions and the
   following disclaimer.

 * Redistributions in binary form must reproduce the above
   copyright notice, this list of conditions and the
   following disclaimer in the documentation and/or other
   materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED
WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR
TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF
ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Unicode CLDR data (emoji readings)

Parts of `src/data/emoji/emoji_data.tsv` used to build `zero_query.tsv`
(emoji readings and descriptions) derive from Unicode CLDR data. The
following license applies to those portions.

```
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```
