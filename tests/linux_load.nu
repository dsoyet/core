# Inserted between the initial two-window layout and the original input test.
def live-clients [] {
    let pids = (^systemctl show --value -p MainPID niri test-egl test-vk | lines | where {|n| $n =~ '^[1-9][0-9]*$' })
    require (($pids | uniq | length) == 3) 'live Niri, EGL and Vulkan clients'
    $pids
}

def load-draw [index: int, vendor: string] {
    # complete waits for the short-lived process and collects its exit status.
    let draw = (^/tmp/tools/draw $index | complete)
    print ($draw.stdout | str trim)
    if $draw.exit_code != 0 { print $draw.stderr }
    require ($draw.exit_code == 0) 'draw exit'
    require ($draw.stdout | str contains ('GPU Virtio-GPU Venus (' + $vendor)) 'selected Venus adapter'
    require ($draw.stdout | str contains 'center=ff0000ff corner=ffff0000') 'draw pixels'
    require ($draw.stdout | str contains 'VENUS-DRAW-PASS') 'draw readback'
}

def load-pair [rounds: int] {
    let original = (live-clients)
    print $'LOAD-PIDS ($original | str join ",")'
    sleep 1sec
    print 'LOAD-BEGIN'
    for i in 1..$rounds {
        load-draw 1 Intel
        load-draw 0 NVIDIA
        require ((live-clients) == $original) 'client changed during load'
        print $'LOAD-ROUND-($i)'
        sleep 6sec
    }
    require ((live-clients) == $original) 'client changed after load'
    print 'LOAD-END'
}
