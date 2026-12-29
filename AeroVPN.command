#!/usr/bin/perl
use strict;
use warnings;
use FindBin;
use IO::Socket::INET;
use IPC::Open2;
use POSIX qw(WNOHANG);
use JSON::PP;
use Time::HiRes qw(sleep);

my $web=IO::Socket::INET->new(LocalAddr=>'127.0.0.1',LocalPort=>0,Listen=>8) or die "Cannot bind\n";
my $host='127.0.0.1:'.$web->sockport;
open my $rand,'<','/dev/urandom' or die;
read($rand,my $raw,24)==24 or die;
my $key=unpack('H*',$raw);
close $rand;
open my $page,'<',"$FindBin::Bin/dashboard.html" or die;
my $html=do {local $/; <$page>};
$html =~ s/TOKEN/$key/g;
my ($pid,$reader,$writer,$ip,$time,$speed);
sub stop {
    close $writer if $writer;
    waitpid($pid,0) if $pid;
    ($pid,$reader,$writer,$ip,$time,$speed)=();
}
END {stop()}
$SIG{INT}=$SIG{TERM}=$SIG{HUP}=sub {exit};
$SIG{PIPE}='IGNORE';
sub command {
    my ($verb,$version)=@_;
    if ($pid && waitpid($pid,WNOHANG)!=0) { $pid=0; stop() }
    if ($verb eq 'stop' || $verb eq 'quit') {stop()}
    if (($verb eq 'start' || $verb eq 'google') && !$pid) {
        $pid=open2($reader,$writer,'/usr/bin/perl',"$FindBin::Bin/engine.pl",($verb eq 'google'?'google':'serve'),'en0',$version);
        my $line=<$reader> // '';
        if ($line ne "READY\n") {stop(); chomp $line; return {error=>$line=~/\A(setup|auth|network|denied|permission|missing|version|format|timeout)\z/?$line:'startup'}}
        $verb='probe';
    }
    if ($pid && ($verb eq 'probe' || $verb eq 'speed')) {
        my $down=$verb eq 'speed';
        my @args=$down ? ('-o','/dev/null','-w','%{size_download} %{speed_download}','https://speed.cloudflare.com/__down?bytes=5000000')
                       : ('-w',"\nttfb=%{time_starttransfer}\n",'https://speed.cloudflare.com/cdn-cgi/trace');
        open my $c,'-|','/usr/bin/curl','-q','--noproxy','','-fsS','--max-time','25','--proxy','http://127.0.0.1:18789',@args or die;
        my $result=do {local $/; <$c>};
        my $ok=close $c;
        if ($down) {
            $speed=$ok && $result=~/^5000000 ([0-9.]+)$/ ? sprintf('%.1f Mbps',$1*8e-6) : 'Error';
        } else {
            ($ip,$time)=();
            if ($ok && $result=~/^ip=([0-9a-fA-F:.]+)$/m) {
                $ip=$1;
                $time=sprintf('%.0f ms',$1*1000) if $result=~/^ttfb=([0-9.]+)$/m;
            }
        }
    }
    return {running=>$pid?1:0,ip=>$ip,time=>$time,speed=>$speed};
}
$|=1;
print "AeroVPN http://$host/\nCtrl+C to exit\n";
system('/usr/bin/open',"http://$host/") unless @ARGV && $ARGV[0] eq '--headless';
while (my $s=$web->accept) {
    my $req='';
    eval {
        local $SIG{ALRM}=sub {die};
        alarm 3;
        while (length($req)<8192 && $req!~/\r\n\r\n/) {
            last unless sysread($s,my $buf,1024);
            $req.=$buf;
        }
    };
    alarm 0;
    my ($code,$mime,$body)=('403 Forbidden','text/plain','Forbidden');
    my $quit=0;
    if ($req=~/\r\nHost: \Q$host\E\r\n/i) {
        if ($req=~m{^GET / HTTP/1\.[01]\r\n}) {
            ($code,$mime,$body)=('200 OK','text/html',$html);
        } elsif ($req=~/\r\nOrigin: http:\/\/\Q$host\E\r\n/i && $req=~/\r\nX-Aero: \Q$key\E\r\n/i &&
                 $req=~m{^POST /(start|google|stop|probe|speed|status|quit) HTTP/1\.[01]\r\n}) {
            my $verb=$1;
            my ($version)=$req=~/\r\nX-Version: ([a-z0-9]+)\r\n/i;
            $version //= 'latest';
            $quit=$verb eq 'quit';
            ($code,$mime,$body)=('200 OK','application/json',encode_json(command($verb,$version)));
        }
    }
    print $s "HTTP/1.1 $code\r\nContent-Type: $mime; charset=utf-8\r\nContent-Security-Policy: default-src 'none'; script-src 'nonce-$key'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: ".length($body)."\r\n\r\n$body";
    close $s;
    last if $quit;
}
