valid certificates:
request                                  : ok 
request.async                            : ok 
read                                     : ok 
read.async                               : ok 
download                                 : ok 
download.async                           : ok 
read (redirect)                          : ok 
read.async (redirect)                    : ok 
self-signed certificate:
request                                  : rejected 
request.async                            : rejected 
request in map.parallel                  : rejected 
read                                     : rejected 
read.async                               : rejected 
download                                 : rejected 
download.async                           : rejected 
expired certificate:
read                                     : rejected 
request.async                            : rejected 
wrong host:
read                                     : rejected 
request.async                            : rejected 
