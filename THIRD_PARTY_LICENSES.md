# Third-party licenses

## tomli

The TOML parser in `src/driver/driver_toml.ml`,
`src/driver/driver_toml_parse.ml`, `src/driver/driver_toml_re.ml`,
and `src/driver/driver_toml_state.ml` is an OCaml port of tomli
(https://github.com/hukkin/tomli), version 2.5.0, commit
`43a86ade8b795c6ef9b4ec53372a607cd1ed426f`. The port keeps tomli's
structure, error messages, and error positions; each file names the
tomli module it maps. tomli is also the basis of Python's
standard-library `tomllib` module.

tomli is distributed under the MIT License:

```
MIT License

Copyright (c) 2021 Taneli Hukkinen

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
