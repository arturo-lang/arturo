#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/servers.nim
#=======================================================

#=======================================
# Libraries
#=======================================

import nativesockets, options, strutils, tables, uri
import extras/httpx

import helpers/jsonobject

import vm/values/value

#=======================================
# Types
#=======================================

type
    RequestHandler* = distinct OnRequest
    ServerRequest* = distinct Request
    ServerSettings* = distinct Settings

    ServerResponse* = ref object
        body*       : string
        status*     : HttpCode
        headers*    : string
        

#=======================================
# Helpers
#=======================================

proc ip*(req: ServerRequest): string =
    ip(req.Request)

proc path*(req: ServerRequest): string =
    path(req.Request).get()

proc action*(req: ServerRequest): HttpMethod =
    httpMethod(req.Request).get()

proc headers*(req: ServerRequest): HttpHeaders =
    headers(req.Request).get()

proc body*(req: ServerRequest): string =
    body(req.Request).get()
    
proc newServerResponse*(body = "", status = Http200, headers = ""): ServerResponse =
    ServerResponse(body: body, status: status, headers: headers)

proc headerParam(header: string, name: string): string =
    ## The value of a header's parameter (e.g. the `boundary` in
    ## `multipart/form-data; boundary=xyz`), with or without quotes
    for part in header.split(';')[1..^1]:
        let pair = part.split('=', maxsplit=1)
        if pair.len == 2 and cmpIgnoreCase(pair[0].strip(), name) == 0:
            return pair[1].strip().strip(chars={'"'})

proc parseForm(body: string): Value =
    result = newDictionary()
    for k,v in decodeQuery(body):
        result.d[k] = newString(v)

proc parseMultipart(body: string, boundary: string): Value =
    ## The fields of a `multipart/form-data` body: plain ones as strings
    ## - and files as a dictionary, with their `name`, `type` and `content`
    result = newDictionary()
    if boundary == "": return

    # (every boundary, except for the first one, has a newline before it)
    for part in ("\c\L" & body).split("\c\L--" & boundary)[1..^1]:
        if part.startsWith("--"): break         # that was the last one

        let contentAt = part.find("\c\L\c\L")
        if contentAt < 0: continue
        let content = part[contentAt+4 .. ^1]

        var name, filename, contentType: string
        var isFile = false
        for line in part[0 ..< contentAt].splitLines():
            let header = line.split(':', maxsplit=1)
            if header.len != 2: continue
            case header[0].strip().toLowerAscii():
                of "content-disposition":
                    name = header[1].headerParam("name")
                    filename = header[1].headerParam("filename")
                    isFile = "filename=" in header[1]
                of "content-type":
                    contentType = header[1].strip()
                else: discard

        if name == "": continue

        result.d[name] =
            if isFile:
                newDictionary({
                    "name": newString(filename),
                    "type": newString(contentType),
                    "content": newBinary(cast[seq[byte]](content))
                }.toOrderedTable)
            else:
                newString(content)

proc parseRequestBody*(body: string, contentType: string): Value =
    ## The body of a request, depending on what it says it is
    case contentType.split(';')[0].strip().toLowerAscii():
        of "multipart/form-data":
            return parseMultipart(body, contentType.headerParam("boundary"))
        of "application/json":
            try: return valueFromJson(body)
            except CatchableError: return newString(body)
        of "application/x-www-form-urlencoded", "":
            # it may well be JSON (that's what e.g. `curl -d` sends
            # everything as) or just text, if it doesn't say anything
            try: return valueFromJson(body)
            except CatchableError: discard
            if contentType == "" and '=' notin body: return newString(body)
            return parseForm(body)
        else:
            # (browsers send JSON as plain text, unless told otherwise)
            try:
                let parsed = valueFromJson(body)
                if parsed.kind in {Dictionary, Block}: return parsed
            except CatchableError: discard
            return newString(body)

#=======================================
# Methods
#=======================================

proc respond*(req: ServerRequest, resp: ServerResponse) =
    send(req.Request, resp.status, resp.body, some(resp.body.len), resp.headers)

proc startServer*(handler: RequestHandler, port: int = 18966) =
    let settings = initSettings(port.Port)

    run(handler.OnRequest, settings)