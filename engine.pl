#!/usr/bin/perl
use strict;
use FindBin;
use lib $FindBin::Bin;
use GoogleSecret;
use Routes;
use warnings;
use JSON::PP;
use File::Temp qw(tempdir);
use IO::Socket::INET;
use IO::Select;
use POSIX qw(WNOHANG);
use Time::HiRes qw(sleep);

$|=1;
umask 0077;
my $core='/Applications/Hiddify.app/Contents/Helpers/Hiddify Core.app/Contents/MacOS/Hiddify';
my $dir="$ENV{HOME}/Library/Application Support/apple.hiddify.com/configs";
my $port=18789;
my $mode=shift // 'serve';
if ($mode eq 'identity') {
    my $ok=eval { GoogleSecret::identity() };
    print $ok ? "VERIFIED\n" : "FAILED\n";
    exit($ok ? 0 : 1);
}
if ($mode eq 'drive-auth' || $mode eq 'drive-refresh') {
    die "pipe\n" if -t STDOUT;
    my $grant=eval {
        my $c=GoogleSecret::config();
        my $tokens;
        if ($mode eq 'drive-refresh') {
            my $refresh=<STDIN>;
            chomp $refresh;
            die "auth\n" unless $refresh;
            $tokens=GoogleSecret::request('https://oauth2.googleapis.com/token',GoogleSecret::form(
                grant_type=>'refresh_token',refresh_token=>$refresh,
                client_id=>$c->{client_id},client_secret=>$c->{client_secret}));
        } else {
            $tokens=GoogleSecret::exchange($c,'openid https://www.googleapis.com/auth/drive.appdata');
        }
        die "auth\n" unless ($tokens->{access_token}//'')=~/\A[A-Za-z0-9._~+\/=-]+\z/;
        die "auth\n" if exists $tokens->{scope} && $tokens->{scope}!~m{(?:^| )https://www.googleapis.com/auth/drive\.appdata(?: |$)};
        encode_json({access=>$tokens->{access_token},refresh=>$tokens->{refresh_token}});
    };
    if (!$grant) {exit($@ eq "expired\n" ? 3 : $@ eq "network\n" ? 4 : 1)}
    print $grant;
    exit;
}
my $iface=shift // 'en0';
die "interface\n" unless $iface =~ /^en\d+$/;
die "core\n" unless -x $core;
my $adaptive=(shift // '') eq 'adaptive';
my $data;
if ($mode eq 'cached') {
    my $json=<STDIN>;
    die "profile\n" unless defined $json && length($json)<1048576;
    $data=eval { decode_json($json) } or die "profile\n";
} else {
opendir my $d,$dir or die "profile\n";
my @files=grep {/\.json$/ && -f "$dir/$_" && !-l "$dir/$_"} readdir $d;
die "profile\n" unless @files==1;
open my $in,'<',"$dir/$files[0]" or die "profile\n";
$data=eval { local $/; decode_json(<$in>) } or die "profile\n";
close $in;
}
my @all=@{$data->{outbounds}};
my ($group)=grep {$_->{type} eq 'fallback'} @all;
die "fallback\n" unless $group && @{$group->{outbounds}}==2;
my @nodes;
for my $tag (@{$group->{outbounds}}) {
    my ($n)=grep {$_->{type} eq 'vless' && $_->{tag} eq $tag} @all;
    die "node\n" unless $n && $n->{uuid}=~/^[0-9a-f-]{36}$/i && $n->{server_port}==443 &&
        $n->{tls}{enabled} && !$n->{tls}{insecure} && $n->{tls}{server_name} &&
        $n->{transport}{type} eq 'ws';
    my $ws=$n->{transport};
    push @nodes,{type=>'vless',tag=>'route'.scalar(@nodes),server=>$n->{server},server_port=>443,
        uuid=>$n->{uuid},bind_interface=>$iface,
        tls=>{enabled=>JSON::PP::true,server_name=>$n->{tls}{server_name}},
        transport=>{type=>'ws',path=>$ws->{path},headers=>{Host=>$ws->{headers}{Host}//$n->{tls}{server_name}}}};
}
my $route={type=>'fallback',tag=>'auto',outbounds=>['route0','route1'],blacklist_timeout=>'1m0s'};
if ($mode eq 'export-profile') {
    die "pipe\n" if -t STDOUT;
    print encode_json({outbounds=>[$route,@nodes]});
    exit;
}
if ($mode eq 'test-backup') {
    $nodes[0]{server}='127.0.0.1';
    $nodes[0]{server_port}=1;
    delete $nodes[0]{bind_interface};
}
my $cfg={log=>{disabled=>JSON::PP::true},
    inbounds=>[{type=>'mixed',listen=>'127.0.0.1',listen_port=>$port}],
    outbounds=>[{type=>'fallback',tag=>'auto',outbounds=>['route0','route1'],blacklist_timeout=>'1m0s'},@nodes],
    route=>{final=>'auto'}};
my $selector=$adaptive ? Routes::setup($cfg) : undef;
# TIME_WAIT is normal on rapid reconnect. Do not share a live listener.
my $guard;
for (1..20) {
    $guard=IO::Socket::INET->new(LocalAddr=>'127.0.0.1',LocalPort=>$port,ReuseAddr=>1,Listen=>1);
    last if $guard;
    sleep .1;
}
die "port\n" unless $guard;
my $tmp=tempdir('aerovpn-XXXXXXXX',TMPDIR=>1,CLEANUP=>1);
my $path="$tmp/client.json";
open my $out,'>',$path or die "temp\n";
print $out encode_json($cfg);
close $out or die "temp\n";
close $guard;
my $pid=fork();
die "fork\n" unless defined $pid;
if (!$pid) {
    open STDIN,'<','/dev/null';
    open STDOUT,'>','/dev/null';
    open STDERR,'>&',\*STDOUT;
    exec $core,'-D',$tmp,'srun','-c',$path or POSIX::_exit(1);
}
sub alive {
    return 0 unless $pid;
    return 1 if waitpid($pid,WNOHANG)==0;
    $pid=0;
    return 0;
}
END {
    if (alive()) {
        kill 'TERM',$pid;
        for (1..30) {last unless alive(); sleep .05}
        if (alive()) {kill 'KILL',$pid; waitpid($pid,0)}
    }
}
$SIG{TERM}=$SIG{INT}=$SIG{HUP}=sub {exit};
my $ready;
for (1..80) {
    sleep .1;
    die "startup\n" unless alive();
    if (IO::Socket::INET->new(PeerAddr=>'127.0.0.1',PeerPort=>$port,Timeout=>1)) {
        $ready=1;
        last;
    }
}
unlink $path or die "cleanup\n";
die "timeout\n" unless $ready && alive();
if ($adaptive) {
    my $result=Routes::sample($selector,1);
    die "selector\n" if $result eq 'CONTROL_ERROR';
    print "READY $result\n";
} else {print "READY\n"}
if ($mode =~ /^test/) {
    my @curl=('/usr/bin/curl','-q','--noproxy','','-fsS','--max-time','25','--proxy',"http://127.0.0.1:$port");
    open my $probe,'-|',@curl,'-w',"\nttfb=%{time_starttransfer}\n",'https://speed.cloudflare.com/cdn-cgi/trace' or die "curl\n";
    while (<$probe>) {print if /^(ip|colo|ttfb)=/}
    close $probe or die "probe\n";
    if ($mode eq 'test') {
        system(@curl,'-o','/dev/null','-w',"bytes=%{size_download} Bps=%{speed_download}\n",'https://speed.cloudflare.com/__down?bytes=5000000')==0 or die "speed\n";
    }
    exit;
}
my $watch=IO::Select->new(\*STDIN);
my $next=Time::HiRes::time()+300;
my $round=0;
while (alive()) {
    last if $watch->can_read(1);
    if ($adaptive && Time::HiRes::time()>=$next) {
        my $result=Routes::sample($selector,++$round%6==0);
        print "ROUTE $result\n";
        $next=Time::HiRes::time()+300;
    }
}
