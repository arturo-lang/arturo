#=======================================================
# Arturo
# Programming Language + Bytecode VM compiler
# (c) 2019-2026 Yanis Zafirópulos
#
# @file: helpers/crypto.nim
#=======================================================

## Encryption: AES-256-GCM, through mbedTLS
##
## What `encrypt` gives (& `decrypt` expects):
##
##  - with a key (a :binary of 32 bytes):
##      version (1 byte) + nonce (12 bytes) + ciphertext + tag (16 bytes)
##
##  - with a password (a :string):
##      version (1 byte) + salt (16 bytes) + nonce (12 bytes) + ciphertext + tag (16 bytes)
##
##  (the version - for now: 1 - is also authenticated, as additional data)
##
##      (the key is derived from the password & salt
##      with PBKDF2-HMAC-SHA256, 600,000 iterations)

#=======================================
# Libraries
#=======================================

import std/sysrand

import extras/tls

#=======================================
# Types
#=======================================

type
    GcmContext {.importc: "mbedtls_gcm_context", header: "mbedtls/gcm.h".} = object
    MdContext {.importc: "mbedtls_md_context_t", header: "mbedtls/md.h".} = object
    MdInfo {.importc: "mbedtls_md_info_t", header: "mbedtls/md.h", incompleteStruct.} = object

#=======================================
# Constants
#=======================================

const
    Version         = byte(1)
    KeySize*        = 32
    SaltSize        = 16
    NonceSize       = 12
    TagSize         = 16
    Iterations      = 600_000

    GcmEncrypt      = cint(1)       # MBEDTLS_GCM_ENCRYPT
    CipherIdAes     = cint(2)       # MBEDTLS_CIPHER_ID_AES

var
    MdSha256 {.importc: "MBEDTLS_MD_SHA256", header: "mbedtls/md.h".}: cint

#=======================================
# mbedTLS
#=======================================

proc gcmInit(ctx: ptr GcmContext) {.importc: "mbedtls_gcm_init", header: "mbedtls/gcm.h".}
proc gcmFree(ctx: ptr GcmContext) {.importc: "mbedtls_gcm_free", header: "mbedtls/gcm.h".}
proc gcmSetKey(ctx: ptr GcmContext, cipher: cint, key: ptr byte, keybits: cuint): cint {.importc: "mbedtls_gcm_setkey", header: "mbedtls/gcm.h".}
proc gcmCryptAndTag(ctx: ptr GcmContext, mode: cint, length: csize_t, iv: ptr byte, ivLen: csize_t, add: ptr byte, addLen: csize_t, input: ptr byte, output: ptr byte, tagLen: csize_t, tag: ptr byte): cint {.importc: "mbedtls_gcm_crypt_and_tag", header: "mbedtls/gcm.h".}
proc gcmAuthDecrypt(ctx: ptr GcmContext, length: csize_t, iv: ptr byte, ivLen: csize_t, add: ptr byte, addLen: csize_t, tag: ptr byte, tagLen: csize_t, input: ptr byte, output: ptr byte): cint {.importc: "mbedtls_gcm_auth_decrypt", header: "mbedtls/gcm.h".}

proc mdInfoFromType(kind: cint): ptr MdInfo {.importc: "mbedtls_md_info_from_type", header: "mbedtls/md.h".}
proc mdInit(ctx: ptr MdContext) {.importc: "mbedtls_md_init", header: "mbedtls/md.h".}
proc mdFree(ctx: ptr MdContext) {.importc: "mbedtls_md_free", header: "mbedtls/md.h".}
proc mdSetup(ctx: ptr MdContext, info: ptr MdInfo, hmac: cint): cint {.importc: "mbedtls_md_setup", header: "mbedtls/md.h".}
proc hmacStarts(ctx: ptr MdContext, key: ptr byte, keyLen: csize_t): cint {.importc: "mbedtls_md_hmac_starts", header: "mbedtls/md.h".}
proc hmacUpdate(ctx: ptr MdContext, input: ptr byte, length: csize_t): cint {.importc: "mbedtls_md_hmac_update", header: "mbedtls/md.h".}
proc hmacFinish(ctx: ptr MdContext, output: ptr byte): cint {.importc: "mbedtls_md_hmac_finish", header: "mbedtls/md.h".}
proc hmacReset(ctx: ptr MdContext): cint {.importc: "mbedtls_md_hmac_reset", header: "mbedtls/md.h".}

proc zeroize(buf: pointer, length: csize_t) {.importc: "mbedtls_platform_zeroize", header: "mbedtls/platform_util.h".}

#=======================================
# Helpers
#=======================================

template at(s: openArray[byte], i = 0): ptr byte =
    # (C wants a NULL for nothing)
    (if s.len > i: unsafeAddr s[i] else: nil)

proc deriveKey(password: openArray[byte], salt: openArray[byte]): array[KeySize, byte] =
    ## PBKDF2-HMAC-SHA256 (RFC 8018), for a single block
    ## (that's all we need: a key of 32 bytes)
    var ctx: MdContext
    mdInit(addr ctx)
    doAssert mdSetup(addr ctx, mdInfoFromType(MdSha256), 1) == 0

    var u: array[KeySize, byte]
    let blockIndex = [byte 0, 0, 0, 1]

    doAssert hmacStarts(addr ctx, password.at, csize_t(password.len)) == 0
    discard hmacUpdate(addr ctx, salt.at, csize_t(salt.len))
    discard hmacUpdate(addr ctx, blockIndex.at, 4)
    discard hmacFinish(addr ctx, addr u[0])
    result = u

    for _ in 2..Iterations:
        discard hmacReset(addr ctx)
        discard hmacUpdate(addr ctx, addr u[0], KeySize)
        discard hmacFinish(addr ctx, addr u[0])
        for i in 0..<KeySize:
            result[i] = result[i] xor u[i]

    zeroize(addr u[0], KeySize)
    mdFree(addr ctx)

proc gcm(key: openArray[byte], nonce: openArray[byte], input: openArray[byte], output: var seq[byte], tag: openArray[byte], encrypting: bool): bool =
    let version = [Version]
    ## encrypt (writing the tag) or decrypt (checking it)
    var ctx: GcmContext
    gcmInit(addr ctx)
    output = newSeq[byte](input.len)
    result = gcmSetKey(addr ctx, CipherIdAes, key.at, cuint(KeySize * 8)) == 0
    if result:
        if encrypting:
            result = gcmCryptAndTag(addr ctx, GcmEncrypt, csize_t(input.len), nonce.at, NonceSize, version.at, 1, input.at, output.at, TagSize, tag.at) == 0
        else:
            result = gcmAuthDecrypt(addr ctx, csize_t(input.len), nonce.at, NonceSize, version.at, 1, tag.at, TagSize, input.at, output.at) == 0
    gcmFree(addr ctx)

#=======================================
# Methods
#=======================================

proc encryptBytes*(data: openArray[byte], key: openArray[byte], isPassword: bool): seq[byte] =
    ## encrypt given data, with given key (32 bytes) or password
    var salt: seq[byte]
    var derived: array[KeySize, byte]
    if isPassword:
        salt = urandom(SaltSize)
        derived = deriveKey(key, salt)

    let nonce = urandom(NonceSize)
    var ciphertext: seq[byte]
    var tag = newSeq[byte](TagSize)
    let ok = if isPassword: gcm(derived, nonce, data, ciphertext, tag, encrypting=true)
             else: gcm(key, nonce, data, ciphertext, tag, encrypting=true)
    zeroize(addr derived[0], KeySize)
    doAssert ok

    result = @[Version] & salt & nonce & ciphertext & tag

proc decryptBytes*(data: openArray[byte], key: openArray[byte], isPassword: bool, output: var seq[byte]): bool =
    ## decrypt given data, with given key (32 bytes) or password
    ## (false: wrong key or password, or corrupted data)
    let start = if isPassword: 1 + SaltSize else: 1
    if data.len < start + NonceSize + TagSize or data[0] != Version:
        return false

    template nonce(): untyped = data.toOpenArray(start, start + NonceSize - 1)
    template ciphertext(): untyped = data.toOpenArray(start + NonceSize, data.high - TagSize)
    template tag(): untyped = data.toOpenArray(data.len - TagSize, data.high)

    if isPassword:
        var derived = deriveKey(key, data.toOpenArray(1, start - 1))
        result = gcm(derived, nonce, ciphertext, output, tag, encrypting=false)
        zeroize(addr derived[0], KeySize)
    else:
        result = gcm(key, nonce, ciphertext, output, tag, encrypting=false)

    if not result:
        output = @[]
