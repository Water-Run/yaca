yaca 1.0.0: Third-Party Notices
===============================

.. image:: logo.svg
   :alt: yaca logo
   :width: 144
   :align: right

**Yet Another Coding Agent**, a portable AI agent for Windows.

:Status:    Development version, not yet released.
            Target qualification pending.
:Platforms: Windows XP SP3 through Windows 11 (design target), x86 and x64
:License:   GNU General Public License v3.0 for yaca.
            See `LICENSE <LICENSE>`__.
:Copyright: © 2026 WaterRun

User guide: `English <README.rst>`__ | `简体中文 <README-zh.rst>`__

.. contents:: Contents
   :depth: 1
   :local:


1. Components
-------------

The following components are included in ``yaca.exe``. Their respective
licenses apply to the parts supplied by each project.

===========================  ======================  ========================
Component                    Purpose                 License
===========================  ======================  ========================
`Lua`_ 5.5.1                 Application runtime     MIT License (section 2)
`libssh2`_ 1.11.1            SSH commands            BSD license (section 5)
`Expat`_ 2.11.0              XML parser              MIT License (section 4)
`MD4C`_ 0.6.0                Markdown parser         MIT License (section 3)
`Mbed TLS`_ 3.6.7            HTTPS connections       Apache License 2.0
`libarchive`_ 3.8.11         Archive readers         BSD license (section 6)
`zlib`_ 1.4                  Compression             zlib License
`Mozilla CA list`_           Trusted certificates    Mozilla Public License
                                                     2.0
`luainstaller`_ 1.9.0        Application launcher    GNU Lesser General
                                                     Public License v3.0
`MinGW-w64`_                 Windows startup code    ZPL 2.1
libgcc, GCC 16               Compiler runtime        GCC Runtime Library
                                                     Exception
===========================  ======================  ========================

The Mbed TLS entropy source is adapted for Windows XP. The certificate
bundle is the Mozilla root list dated 2026-08-13, distributed by the
curl project.

The LuaInstaller launcher is adapted for optional Windows entry points,
a compressed Lua bootstrap and compressed relinking materials. zlib is
copyright 1995-2026 Jean-loup Gailly and Mark Adler.

The connection presets identify DeepSeek, Xiaomi MiMo, OpenAI GPT,
Anthropic Claude, Google Gemini, Grok, MiniMax, GLM, Qwen, Kimi, Poe
and Alibaba Cloud Bailian.
The service names and icons belong to their respective owners.
Their use here identifies the service associated with each preset.
The GitHub mark identifies links to the project on GitHub and belongs
to GitHub, Inc.

The credits page and the user guide show two project logos without
alteration. The Lua logo is copyright © 1998 Lua.org, graphic design
by Alexandre Nakonechnyj, and is used under the `Lua logo terms`_. The
`MinGW-w64 logo`_ by Dave Gauer is licensed under `CC BY-SA 4.0`_; the
copy here is a raster of the original SVG.

.. _Lua logo terms: https://www.lua.org/images/
.. _MinGW-w64 logo: https://github.com/ratfactor/mingw-w64-logo
.. _CC BY-SA 4.0: https://creativecommons.org/licenses/by-sa/4.0/

.. _Lua: https://www.lua.org/
.. _zlib: https://zlib.net/zlib_license.html
.. _libssh2: https://libssh2.org/
.. _libarchive: https://github.com/libarchive/libarchive/tree/v3.8.11
.. _Expat: https://github.com/libexpat/libexpat/tree/R_2_11_0
.. _MD4C: https://github.com/mity/md4c/tree/v0.6.0
.. _Mbed TLS: https://github.com/Mbed-TLS/mbedtls/tree/mbedtls-3.6.7
.. _Mozilla CA list: https://curl.se/docs/caextract.html
.. _luainstaller: https://github.com/Water-Run/luainstaller/tree/v1.9.0
.. _MinGW-w64: https://www.mingw-w64.org/


2. Lua license notice
---------------------

::

   Copyright (C) 1994-2026 Lua.org, PUC-Rio.

   Permission is hereby granted, free of charge, to any person obtaining
   a copy of this software and associated documentation files (the
   "Software"), to deal in the Software without restriction, including
   without limitation the rights to use, copy, modify, merge, publish,
   distribute, sublicense, and/or sell copies of the Software, and to
   permit persons to whom the Software is furnished to do so, subject to
   the following conditions:

   The above copyright notice and this permission notice shall be
   included in all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
   EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
   MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
   IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
   CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
   TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
   SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.


3. MD4C license notice
----------------------

::

   Copyright © 2016-2026 Martin Mitáš

   Permission is hereby granted, free of charge, to any person obtaining a
   copy of this software and associated documentation files (the “Software”),
   to deal in the Software without restriction, including without limitation
   the rights to use, copy, modify, merge, publish, distribute, sublicense,
   and/or sell copies of the Software, and to permit persons to whom the
   Software is furnished to do so, subject to the following conditions:

   The above copyright notice and this permission notice shall be included
   in all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS
   OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
   THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
   LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
   FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
   DEALINGS IN THE SOFTWARE.


4. Expat license notice
-----------------------

::

   Copyright (c) 1998-2000 Thai Open Source Software Center Ltd and
   Clark Cooper
   Copyright (c) 2001-2025 Expat maintainers

   Permission is hereby granted, free of charge, to any person obtaining
   a copy of this software and associated documentation files (the
   "Software"), to deal in the Software without restriction, including
   without limitation the rights to use, copy, modify, merge, publish,
   distribute, sublicense, and/or sell copies of the Software, and to
   permit persons to whom the Software is furnished to do so, subject to
   the following conditions:

   The above copyright notice and this permission notice shall be included
   in all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
   EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
   MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
   IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
   CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
   TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
   SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.


5. libssh2 license notice
-------------------------

::

   Copyright (C) 2004-2007 Sara Golemon <sarag@libssh2.org>
   Copyright (C) 2005,2006 Mikhail Gusarov <dottedmag@dottedmag.net>
   Copyright (C) 2006-2007 The Written Word, Inc.
   Copyright (C) 2007 Eli Fant <elifantu@mail.ru>
   Copyright (C) 2009-2023 Daniel Stenberg
   Copyright (C) 2008, 2009 Simon Josefsson
   Copyright (C) 2000 Markus Friedl
   Copyright (C) 2015 Microsoft Corp.
   All rights reserved.

   Redistribution and use in source and binary forms,
   with or without modification, are permitted provided
   that the following conditions are met:

     Redistributions of source code must retain the above
     copyright notice, this list of conditions and the
     following disclaimer.

     Redistributions in binary form must reproduce the above
     copyright notice, this list of conditions and the following
     disclaimer in the documentation and/or other materials
     provided with the distribution.

     Neither the name of the copyright holder nor the names
     of any other contributors may be used to endorse or
     promote products derived from this software without
     specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
   CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
   INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
   OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
   ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
   CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
   SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING,
   BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
   SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
   INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
   WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
   NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE
   USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY
   OF SUCH DAMAGE.


6. libarchive license notices
-----------------------------

The application uses selected readers from libarchive 3.8.11. The PPMd
code is based on work by Dmitry Shkarin and Igor Pavlov in the public
domain. The BLAKE2 reference routines by Samuel Neves are used under
CC0 1.0. The following notices apply to the included BSD sources.

.. code:: text

   Copyright (c) 2003-2007 Kees Zeelenberg
   Copyright (c) 2003-2023 Tim Kientzle
   Copyright (c) 2009 Joerg Sonnenberger
   Copyright (c) 2009-2012,2014 Michihiro NAKAJIMA
   Copyright (c) 2011 Andres Mejia
   Copyright (c) 2016 Martin Matuska
   Copyright (c) 2018 Grzegorz Antoniak (http://antoniak.org)
   Copyright © 2025 ARJANEN Loïc Jean David
   All rights reserved.

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions
   are met:
   1. Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
   2. Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.

   THIS SOFTWARE IS PROVIDED BY THE AUTHOR(S) ``AS IS'' AND ANY EXPRESS OR
   IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
   OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
   IN NO EVENT SHALL THE AUTHOR(S) BE LIABLE FOR ANY DIRECT, INDIRECT,
   INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
   NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
   DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
   THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
   (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
   THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
