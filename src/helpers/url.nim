#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/url.nim
#=======================================================

#=======================================
# Libraries
#=======================================

when not defined(WEB):
    import re
else:
    import std/jsre
import strutils, tables, uri

import vm/values/value

#=======================================
# Methods
#=======================================

# TODO(Helpers/url) verify `isUrl` is working right & testing for valid URLs
#  Currently, our `isUrl` works with a RegEx - which looks pretty shady. If there's a better and more standards-compliant way to do it, we should - since lot's of things are based on this one.
#  labels: helpers, enhancement, open discussion

func isUrl*(s: string): bool {.inline.} =
    # (both RegExes need one of these prefixes - so anything
    # else, like a plain path, doesn't have to go through them)
    if not (s.startsWith("http") or s.startsWith("localhost:")):
        return false

    when not defined(WEB):
        return s.match(re"^localhost:\d+(?:[/?#][\w\-\._~:/?#[\]@!\$&'\(\)\*\+,;=%\x80-\xff]*)?$") or s.match(re"^https?:\/\/(?:[\w\-\._~!\$&'\(\)\*\+,;=:%\x80-\xff]*@)?(?:[\w\x80-\xff][\w.\-\x80-\xff]*|\[[0-9a-fA-F:.]+\])(?::\d*)?(?:[/?#][\w\-\._~:/?#[\]@!\$&'\(\)\*\+,;=%\x80-\xff]*)?$")
    else:
        # (the same RegExes - with JS strings being UTF-16, 
        # `\x80-\xff` becomes `\u0080-\uffff`)
        let str = cstring(s)
        return str.contains(newRegExp(cstring(r"^localhost:\d+(?:[/?#][\w\-\._~:/?#[\]@!\$&'\(\)\*\+,;=%\u0080-\uffff]*)?$"))) or str.contains(newRegExp(cstring(r"^https?:\/\/(?:[\w\-\._~!\$&'\(\)\*\+,;=:%\u0080-\uffff]*@)?(?:[\w\u0080-\uffff][\w.\-\u0080-\uffff]*|\[[0-9a-fA-F:.]+\])(?::\d*)?(?:[/?#][\w\-\._~:/?#[\]@!\$&'\(\)\*\+,;=%\u0080-\uffff]*)?$")))

func parseUrlComponents*(s: string): OrderedTable[string,Value] {.inline.} =
    var res = initUri()
    parseUri(s, res)

    result = {
        "scheme":   newString(res.scheme),
        "host":     newString(res.hostname),
        "port":     newString(res.port),
        "user":     newString(res.username),
        "password": newString(res.password),
        "path":     newString(res.path),
        "query":    newString(res.query),
        "anchor":   newString(res.anchor)
        }.toOrderedTable
        
func urlencode*(s: string, encodeSpaces = false, encodeSlashes = false, encodeColons = true): string =
    result = newStringOfCap(s.len + s.len shr 2)
    let fromSpace = if encodeSpaces: "%20" else: "+"
    let fromSlash = if encodeSlashes: "%2F" else: "/"
    let fromColon = if encodeColons: "%3A" else: ":"
    for c in s:
        case c
            of 'a'..'z', 'A'..'Z', '0'..'9', '-', '.', '_', '~': add(result, c)
            of ' ': add(result, fromSpace)
            of '/': add(result, fromSlash)
            of ':': add(result, fromColon)
            else:
                add(result, '%')
                add(result, toHex(ord(c), 2))