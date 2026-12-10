program tab_contract;
{$mode delphiunicode}{$codepage utf8}{$H+}
uses SysUtils, Math, nc_char_lm, nc_char_lm_traditional, nc_cache_policy;
type
    TOld = class(TInterfacedObject, IncCharLm, IncCharLmContinue)
        calls, raw: Integer; token: string; score: Single;
        function char_lm_ready: Boolean;
        function score_texts(const context: string; const texts: TArray<string>;
            const min_count, max_nodes: Integer; out logp: TArray<Single>): Integer;
        function continue_text(const context, text: string; const max_chars: Integer;
            out chars: TArray<string>; out logp: TArray<Single>): Integer;
    end;
    TNew = class(TOld, IncCharLmContinueThreshold)
        new_calls: Integer;
        function continue_text_threshold(const context, text: string; const max_chars: Integer;
            const min_probability: Double; out chars: TArray<string>; out logp: TArray<Single>): Integer;
    end;
procedure check(ok: Boolean);
begin if not ok then raise Exception.Create('Tab consumer contract failed'); end;
function TOld.char_lm_ready: Boolean;
begin Result := True; end;
function TOld.score_texts(const context: string; const texts: TArray<string>;
    const min_count, max_nodes: Integer; out logp: TArray<Single>): Integer;
begin logp:=nil; Result:=-1; end;
function TOld.continue_text(const context, text: string; const max_chars: Integer;
    out chars: TArray<string>; out logp: TArray<Single>): Integer;
begin
    Inc(calls); check(max_chars=3); chars:=[token]; logp:=[score]; Result:=raw;
end;
function TNew.continue_text_threshold(const context, text: string; const max_chars: Integer;
    const min_probability: Double; out chars: TArray<string>; out logp: TArray<Single>): Integer;
begin
    Inc(new_calls); check(max_chars=3); chars:=[token]; logp:=[score]; Result:=raw;
end;
const cutoffs: array[0..1] of Double = (0.70, 0.85);
var legacy: TOld; modern: TNew; a,b,t: IncCharLm; q: Double; bits,step: Integer; expected: string;
begin
    legacy:=TOld.Create; modern:=TNew.Create; a:=legacy; b:=modern; t:=nc_traditional_char_lm(b);
    g_tab_early_stop:=True;
    legacy.raw:=1; legacy.token:='字'; modern.raw:=1; modern.token:='字';
    for q in cutoffs do begin
        legacy.score:=Ln(q); Move(legacy.score,bits,4);
        for step:=-2 to 2 do begin
            PInteger(@legacy.score)^:=bits+step; modern.score:=legacy.score;
            if Exp(legacy.score)<q then expected:='' else expected:='字';
            check(nc_char_lm_extend_continuation(a,'','文',q)=expected);
            check(nc_char_lm_extend_continuation(b,'','文',q)=expected);
        end;
    end;
    modern.raw:=0; check(nc_char_lm_extend_continuation(b,'','文',0.7)='');
    modern.raw:=-1; check(nc_char_lm_extend_continuation(b,'','文',0.7)='');
    check((modern.calls=0) and (modern.new_calls=12));
    modern.raw:=1; modern.score:=0; modern.token:='后';
    check(nc_char_lm_extend_continuation(t,'','文',0.7)='');
    modern.token:='字'; g_tab_early_stop:=False;
    check(nc_char_lm_extend_continuation(b,'','文',0.7)='字');
    check((modern.calls=1) and (legacy.calls=10));
    check(nc_char_lm_extend_continuation(nil,'','文',0.7)='');
    WriteLn('legacy, threshold boundary, zero, failure, traditional mapping and rollback passed');
end.
