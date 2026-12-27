" mmu" " /chosen" find-package drop get-package-property drop decode-int nip nip constant mmuih
@P@ dup 1000 2a " map" mmuih $call-method
@F@ dup 1000 2a " map" mmuih $call-method
: r! 400 xor @R@ + swap lbflip swap l! ;
: rr 400 xor @R@ + l@ lbflip ;
variable vv
: tm get-msecs 186a0 0 do i vv l! loop get-msecs swap - . ;
: tw get-msecs 186a0 0 do i 2c4 r! loop get-msecs swap - . ;
: tr get-msecs 186a0 0 do 338 rr drop loop get-msecs swap - . ;
: tf get-msecs 186a0 0 do i @F@ l! loop get-msecs swap - . ;
aaa0 1 + . tm tw tr tf tm tw tr tf tm tw tr tf eee0 1 + .
