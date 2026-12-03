#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: extras/libyaml.nim
#=======================================================

## libyaml 0.2.5 (https://github.com/yaml/libyaml - MIT, see libyaml/LICENSE),
## compiled in - through a thin layer over its event API (libyaml/arturo-yaml.c)

#=======================================
# Libraries
#=======================================

import os

#=======================================
# Compilation
#=======================================

const
    LibyamlFlags = "-Os -DHAVE_CONFIG_H -DYAML_DECLARE_STATIC -I" &
                   quoteShell(currentSourcePath().parentDir() / "libyaml")

{.compile("libyaml/api.c", LibyamlFlags).}
{.compile("libyaml/reader.c", LibyamlFlags).}
{.compile("libyaml/scanner.c", LibyamlFlags).}
{.compile("libyaml/parser.c", LibyamlFlags).}
{.compile("libyaml/emitter.c", LibyamlFlags).}
{.compile("libyaml/writer.c", LibyamlFlags).}
{.compile("libyaml/arturo-yaml.c", LibyamlFlags).}

#=======================================
# Types
#=======================================

type
    YamlReader* = distinct pointer
    YamlWriter* = distinct pointer

    # yaml_event_type_t
    YamlEvent* = enum
        yamlError           = -1
        yamlNoEvent         = 0
        yamlStreamStart
        yamlStreamEnd
        yamlDocumentStart
        yamlDocumentEnd
        yamlAlias
        yamlScalar
        yamlSequenceStart
        yamlSequenceEnd
        yamlMappingStart
        yamlMappingEnd

    # yaml_scalar_style_t
    YamlScalarStyle* = enum
        yamlAnyStyle        = 0
        yamlPlain
        yamlSingleQuoted
        yamlDoubleQuoted
        yamlLiteral
        yamlFolded

#=======================================
# Reader
#=======================================

proc yamlReaderNew*(input: cstring, size: csize_t): YamlReader {.importc: "ayaml_reader_new", cdecl.}
proc yamlReaderFree*(r: YamlReader) {.importc: "ayaml_reader_free", cdecl.}

proc yamlNextEvent(r: YamlReader): cint {.importc: "ayaml_next", cdecl.}
proc yamlScalarValue(r: YamlReader, len: var csize_t): cstring {.importc: "ayaml_scalar", cdecl.}
proc yamlScalarStyleRaw(r: YamlReader): cint {.importc: "ayaml_scalar_style", cdecl.}
proc yamlTag*(r: YamlReader): cstring {.importc: "ayaml_tag", cdecl.}
proc yamlAnchor*(r: YamlReader): cstring {.importc: "ayaml_anchor", cdecl.}
proc yamlError*(r: YamlReader): cstring {.importc: "ayaml_error", cdecl.}
proc yamlErrorLine*(r: YamlReader): csize_t {.importc: "ayaml_error_line", cdecl.}
proc yamlErrorColumn*(r: YamlReader): csize_t {.importc: "ayaml_error_column", cdecl.}

proc yamlNext*(r: YamlReader): YamlEvent {.inline.} =
    YamlEvent(yamlNextEvent(r))

proc yamlScalar*(r: YamlReader): string =
    var len: csize_t
    let value = yamlScalarValue(r, len)
    result = newString(len)
    if len > 0:
        copyMem(addr result[0], value, len)

proc yamlScalarStyle*(r: YamlReader): YamlScalarStyle {.inline.} =
    YamlScalarStyle(yamlScalarStyleRaw(r))

#=======================================
# Writer
#=======================================

proc yamlWriterNew*(indent: cint): YamlWriter {.importc: "ayaml_writer_new", cdecl.}
proc yamlWriterFree*(w: YamlWriter) {.importc: "ayaml_writer_free", cdecl.}

proc yamlWriterOutputRaw(w: YamlWriter, len: var csize_t): cstring {.importc: "ayaml_writer_output", cdecl.}
proc yamlWriterError*(w: YamlWriter): cstring {.importc: "ayaml_writer_error", cdecl.}

proc yamlEmitStart*(w: YamlWriter): cint {.importc: "ayaml_emit_start", cdecl.}
proc yamlEmitEnd*(w: YamlWriter): cint {.importc: "ayaml_emit_end", cdecl.}
proc yamlEmitScalarRaw(w: YamlWriter, value: cstring, len: csize_t, style: cint): cint {.importc: "ayaml_emit_scalar", cdecl.}
proc yamlEmitSequenceStart*(w: YamlWriter, flow: cint): cint {.importc: "ayaml_emit_sequence_start", cdecl.}
proc yamlEmitSequenceEnd*(w: YamlWriter): cint {.importc: "ayaml_emit_sequence_end", cdecl.}
proc yamlEmitMappingStart*(w: YamlWriter, flow: cint): cint {.importc: "ayaml_emit_mapping_start", cdecl.}
proc yamlEmitMappingEnd*(w: YamlWriter): cint {.importc: "ayaml_emit_mapping_end", cdecl.}

proc yamlEmitScalar*(w: YamlWriter, value: string, style: YamlScalarStyle): cint {.inline.} =
    yamlEmitScalarRaw(w, value.cstring, csize_t(value.len), cint(ord(style)))

proc yamlWriterOutput*(w: YamlWriter): string =
    var len: csize_t
    let output = yamlWriterOutputRaw(w, len)
    result = newString(len)
    if len > 0:
        copyMem(addr result[0], output, len)
