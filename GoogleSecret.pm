package GoogleSecret;
use strict;
use warnings;
use IO::Socket::INET;
use IO::Select;
use IPC::Open2;
use JSON::PP;
use Digest::SHA qw(sha256);
use MIME::Base64 qw(encode_base64url decode_base64 encode_base64);

sub random {
    open my $fh,'<','/dev/urandom' or die "auth\n";
    read($fh,my $buf,32)==32 or die "auth\n";
    return encode_base64url($buf);
}
sub form {
    my %items=@_;
    return join '&',map {
        my $v=$items{$_};
        $v=~s/([^a-zA-Z0-9._~-])/sprintf("%%%02X",ord($1))/ge;
        "$_=$v"
    } sort keys %items;
}
sub config {
    my $path="$ENV{HOME}/Library/Application Support/AeroVPN/google.json";
    my @stat=lstat $path;
    die "setup\n" unless @stat && -f _ && $stat[4]==$< && !($stat[2]&0077) && $stat[7]<65536;
    open my $f,'<',$path or die "setup\n";
    my $c=eval {local $/; decode_json(<$f>)->{installed}} or die "setup\n";
    die "setup\n" unless ref($c) eq 'HASH' && ($c->{client_id}//'')=~/\A[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com\z/
        && ($c->{project_id}//'')=~/\A[a-z][a-z0-9-]{4,28}[a-z0-9]\z/
        && ($c->{client_secret}//'')=~/\A[\w-]+\z/;
    return $c;
}
sub callback {
    my ($req,$host,$state)=@_;
    return unless $req=~/\r\nHost: \Q$host\E\r\n/i && $req=~m{\AGET /\?([^ ]+) HTTP/1\.[01]\r\n};
    my %params;
    for (split /&/,$1) {
        my ($k,$v)=split /=/,$_,2;
        return if exists $params{$k} || !defined $v;
        $v=~tr/+/ /;
        $v=~s/%([0-9a-f]{2})/chr(hex($1))/ige;
        $params{$k}=$v;
    }
    return unless ($params{state}//'') eq $state;
    die "denied\n" if exists $params{error};
    return $params{code} if ($params{code}//'')=~/\A[!-~]{1,4096}\z/;
    return;
}
sub authorize {
    my ($c,$verifier,$scope)=@_;
    my $server=IO::Socket::INET->new(LocalAddr=>'127.0.0.1',LocalPort=>0,Listen=>4) or die "auth\n";
    my $host='127.0.0.1:'.$server->sockport;
    my $redirect="http://$host/";
    my $state=random();
    my $url='https://accounts.google.com/o/oauth2/v2/auth?'.form(
        client_id=>$c->{client_id},redirect_uri=>$redirect,response_type=>'code',
        scope=>$scope,prompt=>'select_account',
        access_type=>'online',code_challenge=>encode_base64url(sha256($verifier)),
        code_challenge_method=>'S256',state=>$state);
    system('/usr/bin/open',$url)==0 or die "auth\n";
    my $until=time+120;
    my $watch=IO::Select->new($server,\*STDIN);
    local $SIG{PIPE}='IGNORE';
    while (time<$until) {
        my @ready=$watch->can_read(1);
        die "denied\n" if grep {fileno($_)==fileno(STDIN)} @ready;
        next unless @ready;
        my $s=$server->accept or next;
        my $req='';
        eval {
            local $SIG{ALRM}=sub {die};
            alarm 3;
            while ($req!~/\r\n\r\n/ && length($req)<16384) {
                last unless sysread($s,my $buf,2048);
                $req.=$buf;
            }
        };
        alarm 0;
        my $code=eval {callback($req,$host,$state)};
        my $error=$@;
        my $status=$code?'200 OK':'400 Bad Request';
        print $s "HTTP/1.1 $status\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nReturn to AeroVPN to check the result.";
        close $s;
        die "denied\n" if $error;
        return ($code,$redirect) if $code;
    }
    die "timeout\n";
}
# Pass OAuth material over a pipe, never in argv or an environment variable.
sub request {
    my ($url,$input,$bearer)=@_;
    my @args=$bearer ? ('--header','@-') : ('--data-binary','@-');
    my $pid=open2(my $r,my $w,'/usr/bin/curl','-q','-s','--proto','=https','--max-time','20',
        '--max-filesize','131072','-w',"\n%{http_code}",@args,$url);
    local $SIG{PIPE}='IGNORE';
    print $w $input;
    close $w;
    my $raw=do {local $/; <$r>};
    waitpid($pid,0);
    die "network\n" if $? || !$raw || $raw!~s/\n(\d{3})\z//;
    my $status=$1;
    die "permission\n" if $status==403;
    die "missing\n" if $status==404;
    die "auth\n" unless $status==200;
    return eval {decode_json($raw)} || die "auth\n";
}
sub secret {
    my ($version)=@_;
    die "version\n" unless $version=~/\A(?:latest|[1-9][0-9]{0,17})\z/;
    my $c=config();
    my $token=exchange($c,'https://www.googleapis.com/auth/cloud-platform');
    my $path="projects/$c->{project_id}/secrets/aerovpn-vless/versions/$version";
    my $reply=request("https://secretmanager.googleapis.com/v1/$path:access","Authorization: Bearer $token\n",1);
    my $data=$reply->{payload}{data}//'';
    my $uuid=decode_base64($data);
    die "format\n" unless encode_base64($uuid,'') eq $data;
    $uuid=~s/\r?\n\z//;
    die "format\n" unless $uuid=~/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i;
    return $uuid;
}
sub exchange {
    my ($c,$scope)=@_;
    my $verifier=random();
    my ($code,$redirect)=authorize($c,$verifier,$scope);
    my $token=request('https://oauth2.googleapis.com/token',form(
        client_id=>$c->{client_id},client_secret=>$c->{client_secret},code=>$code,
        redirect_uri=>$redirect,grant_type=>'authorization_code',code_verifier=>$verifier))->{access_token};
    die "auth\n" unless ($token//'')=~/\A[A-Za-z0-9._~+\/=-]+\z/;
    return $token;
}
sub identity {
    my $token=exchange(config(),'openid');
    my $who=request('https://openidconnect.googleapis.com/v1/userinfo',"Authorization: Bearer $token\n",1);
    die "auth\n" unless length($who->{sub}//'');
    return 1;
}
1;
