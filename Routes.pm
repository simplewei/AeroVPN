package Routes;
use strict;
use warnings;
use IO::Socket::INET;
use JSON::PP;
use POSIX ();
use IO::Select;
use Time::HiRes qw(time);

sub choose {
    my ($now,$a,$b)=@_;
    return $now unless $a || $b;
    return 1 unless $a;
    return 0 unless $b;
    my @cost=($a,$b);
    return $cost[1-$now] < 0.85*$cost[$now] ? 1-$now : $now;
}

sub setup {
    my ($cfg)=@_;
    my @guards=map {IO::Socket::INET->new(LocalAddr=>'127.0.0.1',LocalPort=>0,Listen=>1) or die "port\n"} 0..2;
    my @ports=map {$_->sockport} @guards;
    open my $rng,'<','/dev/urandom' or die "random\n";
    read($rng,my $raw,32)==32 or die "random\n";
    my $secret=unpack('H*',$raw);
    $cfg->{experimental}={clash_api=>{external_controller=>"127.0.0.1:$ports[2]",secret=>$secret}};
    my @rules;
    for my $i (0,1) {
        push @{$cfg->{inbounds}},{type=>'mixed',tag=>"sample$i",listen=>'127.0.0.1',listen_port=>$ports[$i]};
        push @rules,{inbound=>["sample$i"],action=>'route',outbound=>"route$i"};
    }
    $cfg->{route}{rules}=\@rules;
    $cfg->{route}{final}='adaptive';
    unshift @{$cfg->{outbounds}},
        {type=>'selector',tag=>'adaptive',outbounds=>['auto','reverse'],interrupt_exist_connections=>JSON::PP::false},
        {type=>'fallback',tag=>'reverse',outbounds=>['route1','route0'],blacklist_timeout=>'1m0s'};
    return {ports=>\@ports,secret=>$secret,now=>0,next=>0};
}

sub select_route {
    my ($s,$index)=@_;
    my $port=$s->{ports}[2];
    my $socket=IO::Socket::INET->new(PeerAddr=>'127.0.0.1',PeerPort=>$port,Timeout=>1) or return;
    my $data=encode_json({name=>($index?'reverse':'auto')});
    print $socket "PUT /proxies/adaptive HTTP/1.1\r\nHost: 127.0.0.1:$port\r\nAuthorization: Bearer $s->{secret}\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: ".length($data)."\r\n\r\n$data";
    return unless IO::Select->new($socket)->can_read(2);
    sysread($socket,my $reply,128);
    return $reply=~m{^HTTP/1\.[01] 2\d\d};
}

sub sample {
    my ($s,$large)=@_;
    my $size=$large ? 524288 : 4096;
    my @workers;
    for my $i (0,1) {
        my $pid=open my $fh,'-|','/usr/bin/curl','-q','--noproxy','','-fs','--max-time','9',
            '--proxy',"http://127.0.0.1:$s->{ports}[$i]",'-o','/dev/null',
            '-w','%{http_code} %{size_download} %{time_starttransfer} %{time_total}',
            "https://speed.cloudflare.com/__down?bytes=$size";
        push @workers,$pid ? $fh : undef;
    }
    my (@cost,@label);
    for my $fh (@workers) {
        my $line=$fh ? <$fh> : undef;
        if (defined($line) && close($fh) && $line=~/^200 $size ([0-9.]+) ([0-9.]+)$/) {
            my ($first,$total)=($1,$2);
            my $body=$total-$first;
            # Estimate a 2 MiB fetch, keeping handshake cost separate.
            push @cost,$large ? $first+4*$body : $total;
            push @label,sprintf('%d',1000*$first);
        } else {push @cost,undef;push @label,'-'}
    }
    my $best=choose($s->{now},@cost);
    if ($best!=$s->{now}) {
        if (select_route($s,$best)) {$s->{now}=$best}
        else {return "CONTROL_ERROR"}
    }
    return join(' ',$s->{now},@label);
}
1;
