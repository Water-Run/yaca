yaca 1.0.0: Third-Party Notices
===============================

Components distributed inside yaca, Yet Another Coding Agent, the
portable AI agent for Windows.

:Status:    Development version, not yet released.
            Target qualification pending.
:License:   yaca itself is licensed under the GNU General Public
            License v3.0. See `LICENSE <LICENSE>`__.
:Copyright: © 2026 WaterRun

The user guide is in `README <README.rst>`__ (English) and
`README-zh <README-zh.rst>`__ (简体中文).

.. contents:: Contents
   :depth: 1
   :local:


1. Components
-------------

``yaca.exe`` contains the following third-party software. Each
component remains under its own license.

================================  ====================  ====================
Component                         Purpose               License
================================  ====================  ====================
`Lua`_ 5.5.1                      Application runtime   MIT License; see
                                                        section 2
`Mbed TLS`_ 3.6.7                 HTTPS support, with   Apache License 2.0
                                  an entropy source
                                  compatible with
                                  Windows XP
`Mozilla CA list`_ 2026-08-13     Trusted root          Mozilla Public
                                  certificates          License 2.0
`luainstaller`_ 1.8.3             Packaging tool and    GNU Lesser General
                                  launcher              Public License v3.0
`MinGW-w64`_ and libgcc, GCC 16   Windows startup code  ZPL 2.1 and the GCC
                                  and GCC runtime       Runtime Library
                                  support               Exception, each for
                                                        its own part
================================  ====================  ====================

.. _Lua: https://www.lua.org/
.. _Mbed TLS: https://www.trustedfirmware.org/projects/mbed-tls/
.. _Mozilla CA list: https://curl.se/docs/caextract.html
.. _luainstaller: https://github.com/Water-Run/luainstaller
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
