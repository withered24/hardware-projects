# atspeed.tcl: run an at-speed op list over JTAG (quartus_stp -t)
#
#   quartus_stp -t atspeed.tcl <ops file> <design id, 8 hex digits>
#
# The ops (written by atspeed.py; numbers hex) are the ones atspeed/tb/as_tb.sv
# runs in simulation:
#   W <sel> <addr> <count> <file>   BUF <- file, then WRITE (cmd 1)
#   R <sel> <addr> <count> <file>   READ (cmd 2), then file <- BUF
#   ARGS a0 a1 a2 a3                CTRL[8..11]
#   RUN <max cycles>                RUN (cmd 3), then poll STAT[1] for done
#   RST                             RESET (cmd 4)
#   STAT <file>                     file <- STAT[0..15]
# Prints AS-OK at the end, or AS-FAIL.

set MAGIC 5EB1A702

proc fail {msg} {
    puts "AS-FAIL $msg"
    catch {end_memory_edit}
    exit 1
}

proc read_file {path} {
    set fh [open $path r]
    set d [read $fh]
    close $fh
    return $d
}

proc write_words {path words} {
    set fh [open $path w]
    fconfigure $fh -translation lf
    puts -nonewline $fh "[join $words "\n"]\n"
    close $fh
}

if {[llength $quartus(args)] < 2} { fail "usage: quartus_stp -t atspeed.tcl <ops> <id>" }
set opsf [lindex $quartus(args) 0]
set want_id [string toupper [lindex $quartus(args) 1]]

# ------------------------------------------------------------------ connect
set hw ""
set want_hw "USB-Blaster \[USB-0\]"
if {[info exists ::env(REPLAY_CABLE)]} { set want_hw $::env(REPLAY_CABLE) }
foreach h [get_hardware_names] {
    if {[string equal -nocase $want_hw $h]} { set hw $h; break }
}
if {$hw eq ""} { fail "no cable $want_hw (get_hardware_names: [get_hardware_names])" }
set dev ""
foreach d [get_device_names -hardware_name $hw] {
    if {[string match -nocase "*EP4CE115*" $d] || [string match -nocase "*020F70DD*" $d]} { set dev $d; break }
}
if {$dev eq ""} { fail "no EP4CE115 on $hw (devices: [get_device_names -hardware_name $hw])" }
puts "jtag: $hw / $dev"
if {[catch {begin_memory_edit -hardware_name $hw -device_name $dev} err]} { fail "begin_memory_edit: $err" }

array set idx {}
set seen {}
foreach inst [get_editable_mem_instances -hardware_name $hw -device_name $dev] {
    set i [lindex $inst 0]
    lappend seen [lindex $inst end]
    foreach field [lrange $inst 1 end] {
        if {[lsearch -exact {CTRL STAT BUF} $field] >= 0} { set idx($field) $i }
    }
}
foreach n {CTRL STAT BUF} {
    if {![info exists idx($n)]} { fail "memory instance $n not found (have: $seen); not an at-speed bitstream?" }
}

proc wr {name addr words} {
    global idx ASCENDING
    if {$ASCENDING} { set c [join $words ""] } else { set c [join [lreverse $words] ""] }
    write_content_to_memory -instance_index $idx($name) -start_address $addr \
        -word_count [llength $words] -content $c -content_in_hex
}

proc rd {name addr count} {
    global idx ASCENDING
    set c [read_content_from_memory -instance_index $idx($name) -start_address $addr \
        -word_count $count -content_in_hex]
    set c [string toupper [string trim $c]]
    if {[string length $c] != 8 * $count} { fail "read $name: got [string length $c] hex digits for $count words" }
    set w {}
    for {set k 0} {$k < $count} {incr k} { lappend w [string range $c [expr {8*$k}] [expr {8*$k+7}]] }
    if {$ASCENDING} { return $w } else { return [lreverse $w] }
}

proc rd1 {name addr} {
    # STAT is rewritten every 16 cycles: read until two reads agree
    for {set t 0} {$t < 8} {incr t} {
        set a [lindex [rd $name $addr 1] 0]
        set b [lindex [rd $name $addr 1] 0]
        if {$a eq $b} { return $a }
    }
    fail "unstable read of $name\[$addr\]"
}

proc stat {k} {
    scan [rd1 STAT $k] %x v
    return $v
}

# ------------------------------------------------------------------ calibrate (on BUF)
set ASCENDING 1
wr BUF 0 {A5A5F00D}
wr BUF 1 {0123BEEF}
set both [string toupper [string trim [read_content_from_memory -instance_index $idx(BUF) \
    -start_address 0 -word_count 2 -content_in_hex]]]
if {$both eq "A5A5F00D0123BEEF"} {
    set ASCENDING 1
} elseif {$both eq "0123BEEFA5A5F00D"} {
    set ASCENDING 0
} else {
    fail "calibration: wrote A5A5F00D, 0123BEEF to BUF\[0..1\], read back $both"
}

set magic [rd1 STAT 2]
set sid [rd1 STAT 3]
if {$magic ne $MAGIC} { fail "STAT\[2\] = $magic, want $MAGIC: not an at-speed bitstream" }
if {$sid ne $want_id} { fail "STAT\[3\] = $sid, want $want_id: bitstream for another design or clock" }
set khz [stat 4]
puts "jtag: at-speed bitstream ok, id $sid, [expr {$khz / 1000.0}] MHz"

# ------------------------------------------------------------------ ops
set tok [stat 0]
proc cmd {c sel addr cnt} {
    global tok
    set tok [expr {($tok + 1) & 0xFFFFFFFF}]
    if {$tok == 0} { set tok 1 }
    wr CTRL 1 [list [format %08X $c] [format %08X $sel] [format %08X $addr] [format %08X $cnt]]
    wr CTRL 0 [list [format %08X $tok]]
    set t0 [clock milliseconds]
    while {[stat 0] != $tok} {
        after 2
        if {[clock milliseconds] - $t0 > 30000} { fail "no ack for command $c after 30 s" }
    }
}

foreach line [split [read_file $opsf] "\n"] {
    set f [regexp -all -inline {\S+} $line]
    if {[llength $f] == 0} continue
    set op [lindex $f 0]
    set t0 [clock milliseconds]
    switch -- $op {
        W {
            lassign [lrange $f 1 4] sel addr cnt fn
            set words {}
            foreach l [split [read_file $fn] "\n"] {
                set l [string trim $l]
                if {$l ne ""} { lappend words [format %08X [expr 0x$l]] }
            }
            if {[llength $words] != [expr 0x$cnt]} { fail "$fn: [llength $words] words, want [expr 0x$cnt]" }
            wr BUF 0 $words
            cmd 1 [expr 0x$sel] [expr 0x$addr] [expr 0x$cnt]
            puts "W sel $sel addr $addr: [expr 0x$cnt] words, [expr {[clock milliseconds] - $t0}] ms"
        }
        R {
            lassign [lrange $f 1 4] sel addr cnt fn
            cmd 2 [expr 0x$sel] [expr 0x$addr] [expr 0x$cnt]
            write_words $fn [rd BUF 0 [expr 0x$cnt]]
            puts "R sel $sel addr $addr: [expr 0x$cnt] words, [expr {[clock milliseconds] - $t0}] ms"
        }
        ARGS {
            set w {}
            foreach x [lrange $f 1 4] { lappend w [format %08X [expr 0x$x]] }
            wr CTRL 8 $w
        }
        RUN {
            set maxc [expr 0x[lindex $f 1]]
            # give up after twice the longest run at this clock, plus 10 s
            set limit_ms [expr {int(2.0 * $maxc / $khz) + 10000}]
            cmd 3 0 0 0
            while {([stat 1] & 2) == 0} {
                after 20
                if {[clock milliseconds] - $t0 > $limit_ms} {
                    puts "RUN: no done after [expr {$limit_ms / 1000}] s"
                    break
                }
            }
            set cyc [expr {[stat 5] + ([stat 6] << 32)}]
            puts "RUN: done [expr {([stat 1] >> 1) & 1}], $cyc cycles, [expr {[clock milliseconds] - $t0}] ms wall"
        }
        RST { cmd 4 0 0 0 }
        STAT {
            set w {}
            for {set k 0} {$k < 16} {incr k} { lappend w [rd1 STAT $k] }
            write_words [lindex $f 1] $w
        }
        default { fail "unknown op $op" }
    }
}

end_memory_edit
puts "AS-OK"
exit 0
