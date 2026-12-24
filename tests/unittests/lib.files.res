Created: temp/

>> copy

copy is working well!

>> copy.directory - with empty folders

copy empty directory is working well!

>> copy.directory - with filled folders

copy filled directory is working well!

>> delete

deleted

>> delete.directory - with empty folders

directories deleted!

>> delete.directory - with filled folders

directories & files deleted!

>> move

file.txt moved to dest/

>> move.directory - with empty folders

empty folders created inside input/
empty folders moved to dest/

>> move.directory - with filled folders

filled folders moved to dest/

>> permissions


>> permissions.set

passed!

>> read

Hello, world
This is a multiline File.
:) :string

>> read.binary - file doesn't exist

passed!

>> read.lines

[ :block
    The Language :string
    ------------------------------ :string
     :string
    Arturo is an independently-developed, modern programming language, :string
    vaguely related to various other ones - including but not limited to: :string
    Logo, Rebol, Forth, Ruby, Haskell, D, Smalltalk, Tcl, and Lisp. :string
     :string
    The language has been designed :string
    following some very simple and straightforward principles: :string
     :string
    - Code is just a list of words, symbols and literal values :string
    - Words and symbols within a block are interpreted - when needed - :string
        according to the context :string
    - No reserved words or keywords - :string
        look for them as hard as you can; there are absolutely none :string
]

>> read.json

[ :dictionary
    name     : Arturo :string
    version  : 0.9.83 :string
    build    : b/12 :string
    platform : amd/win10 :string
]

>> read.csv

[ :block
    [ :block
        language :string
         version :string
         platform :string
    ]
    [ :block
        Arturo :string
         0.9.83 :string
         win10 :string
    ]
    [ :block
        Python :string
         3.9 :string
         gnu/linux :string
    ]
    [ :block
        Ruby :string
         3.2.1 :string
         macOS :string
    ]
]

>> read.csv.delimiter

[ :block
    [ :block
        language :string
         version :string
         platform :string
    ]
    [ :block
        Arturo :string
         0.9.83 :string
         win10 :string
    ]
    [ :block
        Python :string
         3.9 :string
         gnu/linux :string
    ]
    [ :block
        Ruby :string
         3.2.1 :string
         macOS :string
    ]
]

>> read.csv.withHeaders

[ :block
    [ :dictionary
        language  : Arturo :string
         version  :  0.9.83 :string
         platform :  win10 :string
    ]
    [ :dictionary
        language  : Python :string
         version  :  3.9 :string
         platform :  gnu/linux :string
    ]
    [ :dictionary
        language  : Ruby :string
         version  :  3.2.1 :string
         platform :  macOS :string
    ]
]

>> read.xml / read.html -- texts with entities

[+] passed!

>> read.html

[ :dictionary
    kind     : document :literal
    children : [ :block
        [ :dictionary
            kind  : doctype :literal
            value : DOCTYPE html :string
        ]
        [ :dictionary
            kind  : text :literal
            value : 
 :string
        ]
        [ :dictionary
            kind     : element :literal
            tag      : html :string
            attrs    : [ :dictionary
            ]
            children : [ :block
                [ :dictionary
                    kind  : text :literal
                    value : 
 :string
                ]
                [ :dictionary
                    kind     : element :literal
                    tag      : body :string
                    attrs    : [ :dictionary
                    ]
                    children : [ :block
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : h2 :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Unordered List with Square Bullets :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : ul :string
                            attrs    : [ :dictionary
                                style : list-style-type:square; :string
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : 
         :string
                                ]
                                [ :dictionary
                                    kind     : element :literal
                                    tag      : li :string
                                    attrs    : [ :dictionary
                                    ]
                                    children : [ :block
                                        [ :dictionary
                                            kind  : text :literal
                                            value : Arturo :string
                                        ]
                                    ]
                                ]
                                [ :dictionary
                                    kind  : text :literal
                                    value : 
         :string
                                ]
                                [ :dictionary
                                    kind     : element :literal
                                    tag      : li :string
                                    attrs    : [ :dictionary
                                    ]
                                    children : [ :block
                                        [ :dictionary
                                            kind  : text :literal
                                            value : Python :string
                                        ]
                                    ]
                                ]
                                [ :dictionary
                                    kind  : text :literal
                                    value : 
         :string
                                ]
                                [ :dictionary
                                    kind     : element :literal
                                    tag      : li :string
                                    attrs    : [ :dictionary
                                    ]
                                    children : [ :block
                                        [ :dictionary
                                            kind  : text :literal
                                            value : Ruby :string
                                        ]
                                    ]
                                ]
                                [ :dictionary
                                    kind  : text :literal
                                    value : 
     :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : p :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : 
         :string
                                ]
                                [ :dictionary
                                    kind  : text :literal
                                    value : Hello
         :string
                                ]
                                [ :dictionary
                                    kind     : element :literal
                                    tag      : br :string
                                    attrs    : [ :dictionary
                                    ]
                                    children : [ :block
                                    ]
                                ]
                                [ :dictionary
                                    kind  : text :literal
                                    value : 
         :string
                                ]
                                [ :dictionary
                                    kind  : text :literal
                                    value : World
     :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
 :string
                        ]
                    ]
                ]
                [ :dictionary
                    kind  : text :literal
                    value : 
 :string
                ]
            ]
        ]
    ]
]

>> read.xml

[ :dictionary
    kind     : document :literal
    children : [ :block
        [ :dictionary
            kind     : element :literal
            tag      : languages :string
            attrs    : [ :dictionary
            ]
            children : [ :block
                [ :dictionary
                    kind  : text :literal
                    value : 
 :string
                ]
                [ :dictionary
                    kind     : element :literal
                    tag      : language :string
                    attrs    : [ :dictionary
                        id : art :string
                    ]
                    children : [ :block
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : name :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Arturo Programming Language :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : author :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Yanis Zafiropulos :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : category :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Scripting and Concatenative :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
 :string
                        ]
                    ]
                ]
                [ :dictionary
                    kind  : text :literal
                    value : 
 :string
                ]
                [ :dictionary
                    kind     : element :literal
                    tag      : language :string
                    attrs    : [ :dictionary
                        id : py :string
                    ]
                    children : [ :block
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : name :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : CPython :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : author :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Guido van Rossum :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : category :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Scripting and Object Oriented :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
 :string
                        ]
                    ]
                ]
                [ :dictionary
                    kind  : text :literal
                    value : 
 :string
                ]
                [ :dictionary
                    kind     : element :literal
                    tag      : language :string
                    attrs    : [ :dictionary
                        id : rb :string
                    ]
                    children : [ :block
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : name :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Ruby :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : author :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Yukihiro Matsumoto :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
     :string
                        ]
                        [ :dictionary
                            kind     : element :literal
                            tag      : category :string
                            attrs    : [ :dictionary
                            ]
                            children : [ :block
                                [ :dictionary
                                    kind  : text :literal
                                    value : Scripting and Object Oriented :string
                                ]
                            ]
                        ]
                        [ :dictionary
                            kind  : text :literal
                            value : 
 :string
                        ]
                    ]
                ]
                [ :dictionary
                    kind  : text :literal
                    value : 
 :string
                ]
            ]
        ]
    ]
]

>> read.markdown

<h1>Arturo Basics</h1>
<blockquote>
<p>Arturo is a very simple language.
Even without any prior experience,
I estimate it would take you roughly half an hour
before you are comfortable enough to write your first program.</p>
</blockquote>
<hr>
<ul>
<li><a href="https://arturo-lang.io/documentation/library">Library</a></li>
<li><a href="https://arturo-lang.io/documentation/examples">Examples</a></li>
</ul>
<h2>First Steps</h2>
<ol>
<li><a href="https://arturo-lang.io/documentation/language/#the-main-components">Main Components</a></li>
<li><a href="https://arturo-lang.io/documentation/language/#precedence-and-evaluation">Precedence &amp; Evaluation</a></li>
<li><a href="https://arturo-lang.io/documentation/language/#scope-and-rules">Scope &amp; Rules</a></li>
</ol>
 :string

>> read.toml

[ :dictionary
    arturo : [ :dictionary
        package : [ :dictionary
            name        : TOML Reader :string
            description : Yet another TOML Reader :string
            version     : 1.0.1 :string
            authors     : [ :block
                author A :string
                author B :string
            ]
            license     : MIT :string
        ]
        config  : [ :dictionary
            version     : ^0.9 :string
            pkg-manager : ^0.2 :string
        ]
    ]
]

>> read.toml -- from ini file

[ :dictionary
    package : [ :dictionary
        name        : TOML Reader :string
        description : Yet another TOML Reader :string
        version     : 1.0.1 :string
        authors     : [ :block
            author A :string
            author B :string
        ]
        license     : MIT :string
    ]
    config  : [ :dictionary
        version     : ^0.9 :string
        pkg-manager : ^0.2 :string
    ]
]

>> read.yaml

[ :dictionary
    name     : YAML Reader :string
    version  : 1.0.1 :string
    authors  : [ :block
        author A :string
        author B :string
    ]
    license  : MIT :string
    stars    : 42 :integer
    big      : 123456789012345678901234567890 :integer
    ratio    : 0.75 :floating
    public   : true :logical
    homepage : null :null
    notes    : first line
second line
 :string
    quoted   : 123 :string
    defaults : [ :dictionary
        os   : linux :string
        arch : amd64 :string
    ]
    build    : [ :dictionary
        arch : arm64 :string
        os   : linux :string
    ]
]
[ :block
    [ :dictionary
        a : 1 :integer
    ]
    [ :dictionary
        b : 2 :integer
    ]
]

>> read.binary

[ :binary
    48 65 6C 6C 6F 2C 20 57 6F 72 6C 64 21 
]

>> read.file

temp/read-file/test.bin :string
error raised as expected!

>> rename

file:  Hello, world! 

>> rename.directory

directory renamed

>> timestamp

all fields are filled: [created accessed modified]

>> zip & unzip -- files from other folders & errors

[+] passed!

>> zip & unzip - README

zipped as dest.zip
unzipped as README.md

>> zip & unzip - src/arturo.nim


>> zip & unzip - destination


>> volume

13 B

>> write

Hello, world!

>> write.append

Hello, world!
Hello, world!
From Arturo's World!

>> write.directory

passed!

>> write.json

{
    "name": "Arturo",
    "version": "1.9.83",
    "build": "b/12",
    "platform": "amd/win10"
}

>> write.json.compact

{"name":"Arturo","version":"1.9.83","build":"b/12","platform":"amd/win10"}
["1/2","1.0+2.0i","01 02",null]

>> write.json - big integers

{"big":123456789012345678901234567890,"negative":-123456789012345678901234567890,"digits":"123456789012345678901234567890"}
[ :dictionary
    big      : 123456789012345678901234567890 :integer
    negative : -123456789012345678901234567890 :integer
    digits   : 123456789012345678901234567890 :string
]

>> write.yaml

name: Arturo
version: 1.9.83
tags:
- fast
- small
- "true"
- ""
nested:
  a: 1
  b: 2.5
  c: null
notes: |-
  first line
  second line
- 1
- 2
- 3

>> write.yaml.compact

{name: Arturo, version: 1.9.83, tags: [fast, small, "true", ""], nested: {a: 1, b: 2.5, c: null}}

>> write.binary

Hello, world!

>> exists?

file does not exist
file exists

>> directory?

directory does not exist
directory exists

>> hidden?

passed!
Removed: temp/

>> read.toml -- dates & mixed arrays

passed!

>> write.json / write.yaml -- quantities

passed!

>> write -- any other value is written as code

Removed: temp/
passed!

>> exists? -- whatever there is at that path

passed!

>> array / dictionary -- from a file

Removed: temp/
passed!
