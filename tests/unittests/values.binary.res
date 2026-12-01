
>> conversions
01 02 03
00 FF
true
true
00 00 00 00 00 00 00 00
3F E0 00 00 00 00 00 00
00
1 2 3 4 

>> set
01 FF 03
true
true
true
01 FF 03

>> comparison & hash
-1
1
0
true
true
[ :block
    [ :binary
        01 
    ]
    [ :binary
        01 05 
    ]
    [ :binary
        03 
    ]
]
true
2

>> join & repeat
[ :binary
    01 02 03 
]
01 2C 02
[ :binary
    00 01 00 01 00 01 
]
07 07

>> slice, take & drop
02 03
01 02
03 04
02 03 04
03 04
true
09 08
09
true

>> first & last
1
01 02
4
03 04
true

>> reverse & empty?
04 03 02 01
03 02 01
false
true

>> index, contains? & in?
2
2
true
true
true
true
false
false
true
true
true
false

>> loop & map
1
2
3
4
2 4 6 8 
01 02 03 04
