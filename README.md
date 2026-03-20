# CPlus3
CPlus3 is a tool for converting c files to c3 files. In its current state, it is reasonably capable of converting header files, although there are a lot of issues that need to be addressed, and c source files are unlikely to parse into anything useful.

## Design Choices
CPlus3 currently handles conversion of c-style macros by running files through GCC's preprocessor before doing any parsing. This means that in a lot of cases the generated file will be platform specific, and that GCC must be installed (and available on $PATH). This can be somewhat worked around by passing arguments directly to GCC via the -g flag. If you have any suggestions on how to handle macros in a better way, please submit an issue!

Given that a lot of c libraries like to define integer constants as macros, CPlus3 does its best to find such macros and toss them into one big constdef currently called Def. This system does not currently check if the macro actually evaluates to an integer expression due to the complexity of such checks, so invalid macros can end up in Def. To work around this, it is possible to pass macro names with the -e flag that should be excluded from Def.

## Compiling
Compiling has only been tested on Linux Mint for now, but it should be relatively straightforward. CPlus3 only relies on tree-sitter, which you can either download from your distribution's package manager or download directly from [here](https://github.com/tree-sitter/tree-sitter/releases). As it is written in C3, you will also need to install the official C3 compiler from [here](https://github.com/c3lang/c3c/releases) if you haven't already.
