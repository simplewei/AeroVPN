use strict;
use warnings;
use Test::More;
use FindBin;
use lib $FindBin::Bin;
use GoogleSecret;
use File::Temp qw(tempdir);
use JSON::PP;
use MIME::Base64 qw(encode_base64);

local $ENV{HOME}=tempdir(CLEANUP=>1);
mkdir "$ENV{HOME}/Library";
mkdir "$ENV{HOME}/Library/Application Support";
my $src="$ENV{HOME}/test.json";
open my $out,'>',$src or die;
print $out encode_json({installed=>{client_id=>'test.apps.googleusercontent.com',project_id=>'example-cloud',client_secret=>'fixture'}});
close $out;
open my $child,'|-',$^X,"$FindBin::Bin/SetupGoogle.command" or die;
print $child "$src\n";
ok(close($child),'installer');
is(GoogleSecret::config()->{project_id},'example-cloud','desktop file');
is(length GoogleSecret::random(),43,'PKCE length');
my $req="GET /?state=ok&code=a%2Fb HTTP/1.1\r\nHost: localhost\r\n\r\n";
is(scalar GoogleSecret::callback($req,'localhost','ok'),'a/b','decode code');
ok(!GoogleSecret::callback($req,'localhost','bad'),'reject state');
ok(!GoogleSecret::callback($req,'other','ok'),'reject wrong host');
is(GoogleSecret::form(a=>'x& y'), 'a=x%26%20y','form escaping');
{
    no warnings 'redefine';
    local *GoogleSecret::authorize=sub {
        is($_[2],'openid','identity-only scope');
        return ('example','http://127.0.0.1:1/');
    };
    local *GoogleSecret::request=sub {
        my ($url,$body,$bearer)=@_;
        if (!$bearer) {
            is($url,'https://oauth2.googleapis.com/token','exchange endpoint');
            like($body,qr/code_verifier=/,'PKCE');
            return {access_token=>'test'};
        }
        is($url,'https://openidconnect.googleapis.com/v1/userinfo','identity endpoint');
        return {sub=>'fixture'};
    };
    ok(GoogleSecret::identity(),'verified');
}
# Exercise the same Perl entry points as the app without launching a browser.
for my $mode (qw(drive-auth drive-refresh expired)) {
    my $pid=open my $reply,'-|';
    die unless defined $pid;
    if (!$pid) {
        no warnings 'redefine';
        my $scope='openid https://www.googleapis.com/auth/drive.appdata';
        local *GoogleSecret::authorize=sub {
            die unless $mode eq 'drive-auth' && $_[2] eq $scope;
            return ('example','http://127.0.0.1:1/');
        };
        local *GoogleSecret::request=sub {
            my ($url,$body)=@_;
            die unless $url eq 'https://oauth2.googleapis.com/token';
            return {scope=>$scope,access_token=>'sample',refresh_token=>'fixture'} if $mode eq 'drive-auth';
            die unless $body=~/grant_type=refresh_token/ && $body=~/refresh_token=fixture/;
            die "expired\n" if $mode eq 'expired';
            return {scope=>$scope,access_token=>'new'};
        };
        local @ARGV=($mode eq 'expired'?'drive-refresh':$mode);
        local *STDIN;
        open STDIN,'<',\"fixture\n" or die;
        do "$FindBin::Bin/engine.pl";
        exit 8;
    }
    my $raw=<$reply>;
    close $reply;
    is($? >> 8,$mode eq 'expired'?3:0,"$mode status");
    if ($mode eq 'expired') {ok(!defined $raw,'expired: no grant');next}
    my $grant=decode_json($raw//'{}');
    is($grant->{access},$mode eq 'drive-auth'?'sample':'new',"$mode access");
    is($grant->{refresh},$mode eq 'drive-auth'?'fixture':undef,"$mode refresh");
}
done_testing();
