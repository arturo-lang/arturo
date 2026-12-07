#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: vm/bytecode.nim
#=======================================================

## Module for manipulation Arturo's bytecode

#=======================================
# Libraries
#=======================================

when not defined(WEB):
    import os, streams

    import extras/miniz

import opcodes
export opcodes

#=======================================
# Constants
#=======================================

when not defined(WEB):
    const
        BcodeMagic              = uint32(0x86BC0DE0)
        BcodeMagicCompressed    = uint32(0x86BC0DE1)

#=======================================
# Methods
#=======================================

proc writeBytecode*(dataSeg: string, codeSeg: seq[byte], target: string, compressed = false): bool =
    when not defined(WEB):
        var f = newFileStream(target, fmWrite)
        if not f.isNil:
            defer: f.close()

            var finalDataSeg = dataSeg
            var finalCodeSeg = codeSeg

            if compressed: f.write(BcodeMagicCompressed)
            else: f.write(BcodeMagic)

            if compressed:
                finalDataSeg = compressString(dataSeg)
                finalCodeSeg = compressBytes(codeSeg)

            # segment lengths are always written as 64-bit integers,
            # so that the file doesn't depend on the platform's `int`

            # write Data Segment
            f.write(int64(len(finalDataSeg)))                       # first its length
            f.write(finalDataSeg)                                   # then the segment itself

            # write Code Segment
            f.write(int64(len(finalCodeSeg)))                       # first its length
            if finalCodeSeg.len > 0:
                f.writeData(addr(finalCodeSeg[0]), finalCodeSeg.len) # write code segment

            return true
        else:
            return false
    else:
        discard

proc readBytecode*(origin: string, dataSeg: var string, codeSeg: var seq[byte]): bool =
    ## Read the bytecode file at `origin` into `dataSeg` and `codeSeg`;
    ## returns false if it doesn't exist or isn't a valid bytecode file
    when not defined(WEB):
        var f = newFileStream(origin, fmRead)
        if f.isNil:
            return false
        defer: f.close()

        try:
            let magic = f.readUint32()
            if magic notin [BcodeMagic, BcodeMagicCompressed]:
                return false
            let compressed = magic == BcodeMagicCompressed

            let fileSize = getFileSize(origin)

            var sz = f.readInt64()                          # read data segment size
            if sz < 0 or sz > fileSize:
                return false

            var dataSegment = f.readStr(int(sz))            # read the data segment contents
            if dataSegment.len != int(sz):
                return false

            sz = f.readInt64()                              # read code segment size
            if sz < 0 or sz > fileSize:
                return false

            var codeSegment = newSeq[byte](int(sz))
            if sz > 0:
                if f.readData(addr(codeSegment[0]), int(sz)) != int(sz):
                    return false

            if compressed:
                dataSegment = uncompressString(dataSegment)
                codeSegment = uncompressBytes(codeSegment)

            dataSeg = dataSegment
            codeSeg = codeSegment

            return true
        except CatchableError:
            return false
    else:
        discard
