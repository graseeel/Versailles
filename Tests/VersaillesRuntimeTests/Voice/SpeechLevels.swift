import Testing

/// How loud people were while they read a sentence aloud, one character per 20 ms: `!` is full scale, and each character after
/// it is one decibel lower. Numbers only, with no sound in them. Where they come from is in `NOTICE`.
struct SpeechLevels: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// The silences of 0.35 s or more inside the sentence, in ms.
    let pauses: [ClosedRange<Int>]
    /// The last word ends here, and the room goes on alone for 1.5 s.
    let lastWord: Int
    let levels: String

    /// A voice that a pause can be told from.
    static let clear = [quietRoom, lowVoice, slowSpeaker, breath, noisyRoom, fan, music]

    static let quietRoom = SpeechLevels(testDescription: "a quiet room", pauses: [4_480...5_280], lastWord: 8_476, levels: #"""
        _```__`_`````ba_``___``_`ac``_^```_U=979GEFEGCF524JNRTTT40//111133;B>?IQPQQMH?7;AOSW\C<D;9DRN=7?ORSOKD@GIJC===\#
        >BLXE:=I;8AOM;569:=;:::77<?778OWYRIF957GLHLHI=:=?EPX[NLKC@AGGCDFHKOF>=<BYXNM:7<9655778;:9888<QXQKEKPRZ]]]FQD?B\#
        KZ]]\^\\[\\]\]^^^]]\]]^^^_^^]^__^_^_^______THCAA?@KIEB:9::=DCA>=<<?@@;65>NOOB;<@HHFFH?6652320/38ILEEMJKMNT[ME@\#
        @IOOPQRSRTUUTUTUUPNF@?AACHNU\^_^^VJKIMOJLJJQSPMEINOMHBDMY\\[[P?8757>@CJRRUZ]][VNLIJFEDHIHIJSZZ[\[\\\_`_`__`_``\#
        `_`c````__```_`ab_`__`_```_`c````__```_`ab_`__`_```_`c````
        """#)

    static let lowVoice = SpeechLevels(testDescription: "a low voice", pauses: [4_480...5_280], lastWord: 8_476, levels: #"""
        kllllllkmllllnnllllllllllnollljllllaIECESQRQSORA>@VZ^a``@<:;====??GNJKU]\]]YTKCGM[_chOHPGEP^ZICK[^`[WPLSUVOIII\#
        JNXdQFIUFDM[YGABEFIGFFFCCHKCCD[ce^UREACSYTXTUIFIKQ\dgZXWOLMSSOPRTW[RJIHNedZYFCHEBAABCDGFEDDDH]d^WQW\^fiiiR]PKN\#
        Wfiihjhhghhjiijkjijijjjjjkjjiklkkkjkkklkklk`TOMMKLWUQNFEFFIPOMJIHHKLLGBAJZ[[NGHLTTRRTKBBA>?><;?DUXQQYVWYZ`gYQL\#
        LU[[\]___`aaaa`aa\ZRLKMMOTZaikkkjcVWUY[VXVV^_\YQUZ[YTNPYehhgg\KDCACJLOV^^agiigbZXUVRQPTUTUV_fgghhhhhkllmlllkll\#
        llmommllkllllllnolmlllkllllmommllkllllllnolmlllkllllmommll
        """#)

    static let slowSpeaker = SpeechLevels(testDescription: "a slow speaker, who breathes in every pause", pauses: [1_600...2_140, 4_190...5_120, 6_520...7_000, 7_640...8_320], lastWord: 12_156, levels: #"""
        ~~~~~~~~~~~~~be~~~~~~~~~~dbs~~ZYYZZA;::;889:<<;9678@BC:6789<BJRUNJM877888:=DGOVUSWYZ\[[\YXZ[Z[[[\\[[\\\Z\Z?67;\#
        ?<;9889:98;=>C?=;:89AFEEG:>=CPII>655659>@EE?88888888;<<;::9;>EPSXZ\YP@:776;EQRMG=784586889;<=>CJRTVYY[[\\\ZZ[Z\#
        ZZZZ\Y[Z\[[X[\][Z\X[]\]]\[]\[Z[^]^]RI@=>;7>HNTSHB898::=CEC<=>??889:97687799:>BEEDC>9799<<?EOUVXWXQNKJLNQW[UYXZ\#
        XYXZ[[ZYZZ\ZYZ\[\^\FI;9999899?C@>;98;<;:;;;>@BADFJTYZ]\Y\[Y[\]]]]^Z]\\][\^Z^\\]]\\\\\ZHC?955=BIP@9557@GGF:4668\#
        BGMPM;74=:447?A@>::::::9<?CEF@6577899;DNPRORQ<9<CFIRVVZY\UX\YX]Q<;@EGPSWN86779:98;BIJLMF:99:BGIFHF9;<=<;99::9=\#
        <=<<AJHLPQPJM<76878;E977;CFG?:>=;:99::=?@?<;=;:<<?AFFHMSQUVUVWUW~~~~~~~~~~~~~ah~~~~~~~~~~ccx~~~~~~~~~~ah~~~~~~\#
        ~~~~ccx~~~~~~~~~~ah~~~
        """#)

    static let breath = SpeechLevels(testDescription: "a breath in the middle of a pause", pauses: [5_280...6_080], lastWord: 11_612, levels: #"""
        klknjmpklnottrokmjqoljotssrknj`cbh\B<76665557<BA>76779GRHIIH877877887777=TYSSI<769?CFEDD=98878888888:<D[elsiqI\#
        C?=98:=CFGGE?978887:?FC>;;?EJIEEEFI<8888887888878;BGEBCDGA87787887898:AKKIIReidcrnsIB>=<<:::878879:888887778=I\#
        [\[PMMP;7798999989888788888999;<;<<<<==AFUajmnl]^Z\_b^]]cbXYWPRTTXX\facaVTVW[\\\XZTPK@@EHIKJD:7777;BBDE8777877\#
        7<CC:866777778777:DIVW`aUJ8878?JKHFFIMB><===><<===<=?CMMMJOeouuTEB?=;98888889:<=?NW`[[MMNOTRK<;<?FEGJN?:;;@KYY\#
        TVUXG<;;:<;<<@LW`eYegifdbddghcZZYZ]OHB?=<<;=;:9<>BA@=<<?CEDCFYaeYB>>=<;;:999;AHMJC=;<=<<=BIORQOMKQD=<;:<<=>?BA\#
        BBCDGLHG@<:986664655567798<@KQMKJA:??kmlmjooljntstqknjmpklmotsrolmjooljntstqknjmpklmotsrolmjooljntstqknjm
        """#)

    static let noisyRoom = SpeechLevels(testDescription: "a noisy room", pauses: [2_680...3_200, 4_640...4_990], lastWord: 9_212, levels: #"""
        QRTSSSQRRTNRSUSUQVQRSRORRTTTSSOPRM>;567:=8645?CCE988<=FMAF:5598768<:557789:9:<==?AEG@=FGJJMK=8<FJMNMD;@FMMKE@@\#
        CCGOFIGGH>@AABEHKFEFJJNQQOOSOPPNLMMLKLOMMOPPNMOMF>5589C;;BIJL75468>==<:74312997668;@@967:<B?<=><>>>?CCBEGG;:;=\#
        =>@CEHIKJHDDDCFKNOLMMLMMQNOLE99;=878:;<::976669<65688AHGE789888677>D:65764458<HJJK@?CE;;:8:>@BKJ@96;;:::;;>??>\#
        ?@@==@DGKI;;;;98=EF>9=BHLJMJ;:;==BKNOC=JHI999999::=B@;;<<>@==?A?=<=<<=<;<@KMNB<==?GKKIA<<=A?><<=;===?@AEBBAECG\#
        IJKPBA@@AAABCGFLMPPPQNOOPUQQRUSSRQRRPPRSTTSSTQRQVNRRVSUSSRQRRPPRSTTSSTQRQVNRRVSUSSRQRRPPRSTTSST
        """#)

    static let fan = SpeechLevels(testDescription: "a fan", pauses: [2_940...3_390], lastWord: 9_148, levels: #"""
        CDFGCGFDEFFEEEHCGGEEGDEDEEGEFGEEECD;77=?=<;?8<@@<55568=D?@:8;>??6444557777675665=A<8>CB???@C<999;BF?E<47797767\#
        778688;<>A?=888888667?:88999:;<<ABEFEFEFEEDCDFFDEDEFDDFEEDEEDD<@EECFCC777767988898889:>BCFDEDEDB;D867789CEDFA9\#
        9778:=CA:788===887;CAA@>?AC=9989ABD756899=9:88777=EECDG<:;=DBB@BB;:;>??@AA:99989<<CCC=;>EFDFGEECE=579879>FDC;<\#
        FEHED66657;9:;CDCF>99<A::9=CC@AABC>;<;<=ACA@@@CE;<@BB@B><;<;=<@@AB@ABEEED=;9:;<?FDC><;9::8;=><9:?FFEF@8:;;;;;@\#
        EA@BEBAAAAAADDDDGDEBDDFFEEFFEFEDEEDFHFEDGEDDFEEGFDEFHFFGGDFFDFDEDEFDEDEFFGDDEGEDFDEEEDEDEGFC
        """#)

    static let music = SpeechLevels(testDescription: "music", pauses: [2_940...3_390], lastWord: 9_148, levels: #"""
        IE@BABCCDDEEFFFHIJLLMIBCCCDCDDDEFFC;77=?>=;?7<<>;65558<B??<9<=??6444557766675665>B<9=DB???@C<:99:@G>F;56798766\#
        668787;=BB@<787878677=998899;<=>@BEHIILNCCECDEEEFGGGBBDDFFGFHF<?EFFGGD7676679889:88899<ACDDDEEDB<D967779DACB@:\#
        97789=DC;789<>>987;AAA@>@AD=::89ACC756779=9;88677>EHFFG=9;>CBB@AB;9:??>ADA;9:989<;>>?;;=CDFFCCBDE=579878=EDD:=\#
        GGIIC76658<99:@DGF>89<A;::=BBBDCEE=:;;<>BA@?@???:;?CCBB=<:<;==?EBBA@AGKIE=;::;<BCCC?<<89;7:;>;:;>EEGE?79;<;;;A\#
        DB@DFEBBCCCDEFGJIIHHIFA@BBDDEEFFEAFDFGHGHGHHFFEGGHIJLC?ABBCDCEFFHCBDFGHIJKDBBDDEFEFGGGHIIIJJ
        """#)

    static let loudFan = SpeechLevels(testDescription: "a fan almost as loud as the voice", pauses: [2_940...3_390], lastWord: 9_148, levels: #"""
        @AA?@??@@B>@@AAABAAA@@A?@@A@@?C@?AC;76;=;;;>6<<=;55658<@><:9:==>6434657866665656<@;7<@?>><=?=9989?A>>:46686866\#
        778687;9>?=;877888668<999898:;<>>@B@@@A?D@A?@AAAA?@@AA>A@?@@@A;>?@@?@?8666667879977889>=@?B@@>>@:@867679?B???8\#
        96778;?=;678;<<877:@??<<=>>:7879=@A755689<9;68676<=@B>A<9:=?=?>??:9;==>@><:7:889;<>@@:;<@AA?@???@=569879;A@>;<\#
        @B@A@65557:79:?=??>89:>999=?A=???@=;;;;;??=>=?<?9:>??A><<;:;;;=>??=??@?@@<;:8:;>??@=9;8:979=<;99<?A?A?79;:;;9=\#
        ?@?AA@?>>??@?@@BAA@@@BA?@@@@=@A@@@@AA@@@AAA@?@@=@AA@AA?BC?@@>?AABAB@?@>@A?@B@???@?@>@AAA@?>A
        """#)
}
