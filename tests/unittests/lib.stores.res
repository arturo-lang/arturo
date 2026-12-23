
>> nested changes are saved - native
2 [99 98]

>> nested changes are saved - json
2 [99 98]

>> nested changes are saved - deferred
2 [99 98]

>> nested changes, through a variable
1 2 3

>> a store that is only read isn't written to
1
true

>> strings are saved as they are, no matter how many times
1 C:\new|user\name|\docs
2 C:\new|user\name|\docs
3 C:\new|user\name|\docs

>> stores as dictionaries
--  
true 0 
false 3 
[ :block
    one :string
    two :string
    three :string
]
1 [2 3] x 
one => 1 
two => [2 3] 
three => x 
[two:[2 3] three:x]
3
two
[two] [[2 3]]
[two] [5]
-- .json 
true 0 
false 3 
[ :block
    one :string
    two :string
    three :string
]
1 [2 3] x 
one => 1 
two => [2 3] 
three => x 
[two:[2 3] three:x]
3
two
[two] [[2 3]]
[two] [5]
-- .deferred 
true 0 
false 3 
[ :block
    one :string
    two :string
    three :string
]
1 [2 3] x 
one => 1 
two => [2 3] 
three => x 
[two:[2 3] three:x]
3
two
[two] [[2 3]]
[two] [5]
-- .db 
true 0 
false 3 
[ :block
    one :string
    two :string
    three :string
]
1 [2 3] x 
one => 1 
two => [2 3] 
three => x 
[two:[2 3] three:x]
3
two
[two] [[2 3]]
[two] [5]
-- .db.deferred 
true 0 
false 3 
[ :block
    one :string
    two :string
    three :string
]
1 [2 3] x 
one => 1 
two => [2 3] 
three => x 
[two:[2 3] three:x]
3
two
[two] [[2 3]]
[two] [5]
