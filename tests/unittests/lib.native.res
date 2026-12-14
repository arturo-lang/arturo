
>> native types
true
false
false
true
false
true
false
true
true
false

>> native types (in functions)
200
true

>> native types (in define)
[x:1 y:2]
true

>> foreign
1.0
1024.0
4.0
1.0 4.0 9.0 16.0 

>> foreign.from
2.5

>> import.library
2.0

>> import.library - C files
20
4
5.0
4
41
42
Library Error
true
true

>> integers, strings & logicals
11
0
42
1234
A

>> argument checks
true
true
true
true
true

>> declaration errors
true
true
true
true
true

>> in modules
0.0
false

>> by reference
0.5
4
0.5
[e:6]

>> by reference (undefined variable)
255
true

>> structs (returned by value)
[quot:3 rem:2]
:divResult
3 2 

>> structs (with NULL pointers in them)
[name:null data:null size:0]
true true 0 
-1
seven true 4 
4

>> arrays & callbacks
3 7 19 42 
42 19 7 3 

>> arrays & callbacks (no write-back)
3 1 2 

>> callback errors
true
true
3 1 2 
1 2 3 

>> long-lived callbacks
true
7 8 9 

>> callbacks (with NULL arguments)
null null null 
1
null hello null 
1
null hello 5 
1

>> function pointers
7
true

>> variadic
10
42-abc-2.5
3.00

>> memory
true
8
AAAA
65
0
4
16705 16705 
true
true

>> binaries (reading)
1
1
1 0 2 
1 0 
[a:1 b:0]
[a:1 b:0] [a:0 b:0] [a:2 b:0] 
true
true
false

>> binaries (writing)
E8 03 00 00
01 00 02 00
FF
-1
2.5
07 08
9223372036854775807
true
true
true
true

>> derived structs
[x:1 y:2 z:3]
12
[x:1 y:2 z:3]

>> arrays of a fixed size
true
false
true
false
[shininess:0.5 params:[1 2 3 4]]
true
20
[shininess:0.5 params:[1.0 2.0 3.0 4.0]]
1 2 3 4 
true
[shininess:0.5 params:[1.0 2.0 3.0 4.0]]
1 2 3 4 5 
1 2 3 4 
01 00 02 00
true
true
true

>> binaries (byte order)
258
513
1 2 
[a:1 b:2]
9 
00 00 03 E8
E8 03 00 00
00 01 FF FE
1 -2 300 
2.5
12 34 56 78 01 02 00 01 00 02 00 00
[magic:305419896 version:258 sizes:[1 2]]

>> packed structs
[magic:19778 size:70 reserved:0 offset:54]
true
14
16
20
[a:7 b:4000000000 c:3.25 d:-5 e:[1 2] f:true]
[a:7 b:4000000000 c:3.25 d:-5 e:[1 2] f:true]
19
[magic:19778 size:70 reserved:0 offset:54]
true
true

>> handles (freed on their own)
0
closed
true
0
on its own
true
true
true
