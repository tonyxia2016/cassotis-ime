program tab_threshold;
{$mode delphiunicode}{$codepage utf8}{$H+}
{ Paired requests captured from the public pinyin corpus. Compare the real
  Pascal Exp(Single) filter and retained score bits on each backend separately. }
uses cwstring, SysUtils, Classes, Dynlibs, Math;
type
    TCreate = function(path: PAnsiChar; threads: Integer; err: PAnsiChar; cap: Integer): Pointer; cdecl;
    TDestroy = procedure(h: Pointer); cdecl;
    TContinue = function(h: Pointer; ctx, prefix: PWideChar; n: Integer; buf: PWideChar;
        cap: Integer; scores: PSingle; timeout: Integer; err: PAnsiChar; errcap: Integer): Integer; cdecl;
    TThreshold = function(h: Pointer; ctx, prefix: PWideChar; n: Integer; threshold: Double;
        buf: PWideChar; cap: Integer; scores: PSingle; timeout: Integer; err: PAnsiChar; errcap: Integer): Integer; cdecl;
    TMetrics = array[0..5, 0..8] of QWord; // nc_lm_metrics_v1
    TSnapshot = procedure(var data: TMetrics); cdecl;
    TMeasure = procedure(enabled: Integer); cdecl;
    TOutput = record
        text: array[0..6] of WideChar;
        scores: array[0..2] of Single;
        count: Integer;
    end;
var
    module: TLibHandle; h: Pointer; create_model: TCreate; destroy: TDestroy; original: TContinue;
    thresholded: TThreshold; snapshot: TSnapshot; measure: TMeasure;
    err: array[0..1023] of AnsiChar;
    before, after: TMetrics;
    graphs, millis: array[Boolean] of QWord;
    retained: array[0..3] of Integer;
    inputs: TStringList;
    rounds, i, r, a, b, accepted, compared: Integer;
    path: UTF8String; line, ctx, prefix: UnicodeString;
    cutoff: Double;
    old, early: TOutput;
function symbol(const name: AnsiString): Pointer;
begin
    Result := GetProcedureAddress(module, name);
    if Result = nil then raise Exception.Create('missing '+name);
end;
function utf16hex(const s: UnicodeString): UnicodeString;
var j: Integer;
begin
    if Length(s) mod 4 <> 0 then raise Exception.Create('invalid fixture');
    SetLength(Result, Length(s) div 4);
    for j := 1 to Length(Result) do Result[j] := WideChar(StrToInt('$'+Copy(s,4*j-3,4)));
end;
procedure invoke(use_cutoff: Boolean; const context, word: UnicodeString; q: Double; out output: TOutput);
var start: QWord;
begin
    output := Default(TOutput);
    snapshot(before);
    start := GetTickCount64;
    if use_cutoff then output.count := thresholded(h,PWideChar(context),PWideChar(word),3,q,
        @output.text[0],7,@output.scores[0],0,@err[0],Length(err))
    else output.count := original(h,PWideChar(context),PWideChar(word),3,
        @output.text[0],7,@output.scores[0],0,@err[0],Length(err));
    Inc(millis[use_cutoff],GetTickCount64-start);
    snapshot(after);
    Inc(graphs[use_cutoff],after[3,2]-before[3,2]);
end;
function filter(const x: TOutput; q: Double; out kept: Integer): UnicodeString;
var pos, width: Integer;
begin
    Result := ''; kept := 0; pos := 0;
    if (x.count < 0) or (x.count > 3) then raise Exception.Create('unexpected count');
    while kept < x.count do begin
        if x.text[pos] = #0 then raise Exception.Create('short UTF-16 output');
        if Exp(x.scores[kept]) < q then Break;
        width := 1;
        if (Ord(x.text[pos]) >= $D800) and (Ord(x.text[pos]) <= $DBFF) then begin
            if (Ord(x.text[pos+1]) < $DC00) or (Ord(x.text[pos+1]) > $DFFF) then raise Exception.Create('broken surrogate');
            width := 2;
        end;
        Result := Result + Copy(UnicodeString(PWideChar(@x.text[0])),pos+1,width);
        Inc(pos,width); Inc(kept);
    end;
end;
function compare(const x, y: TOutput; q: Double): Integer;
var k, n: Integer; left, right: UnicodeString;
begin
    left := filter(x,q,Result); right := filter(y,q,n);
    if (left <> right) or (Result <> n) then raise Exception.CreateFmt('retained text differs at case %d',[i]);
    for k := 0 to n-1 do
        if PCardinal(@x.scores[k])^ <> PCardinal(@y.scores[k])^ then raise Exception.Create('retained logp bits differ');
    Inc(compared);
end;
procedure boundary_single(var x: TOutput);
var adjacent: TOutput; below, above: Double; bits: QWord;
begin
    if x.count < 1 then Exit;
    // Adjacent representable Double cutoffs around the actual Pascal result.
    below := Exp(x.scores[0]); Move(below,bits,8); Inc(bits); Move(bits,above,8);
    if (below > 0) and (above <= 1) then begin
        invoke(True,ctx,prefix,below,adjacent); compare(x,adjacent,below);
        invoke(True,ctx,prefix,above,adjacent); compare(x,adjacent,above);
    end;
end;
begin
    if ParamCount < 3 then begin WriteLn(StdErr,'tab_threshold LIB MODEL TAB_REQUESTS [ROUNDS]'); Halt(2); end;
    DefaultFormatSettings.DecimalSeparator := '.';
    module := LoadLibrary(ParamStr(1)); if module=0 then raise Exception.Create(GetLoadErrorStr);
    create_model := TCreate(symbol('nc_lm_create')); destroy := TDestroy(symbol('nc_lm_destroy'));
    original := TContinue(symbol('nc_lm_continue')); thresholded := TThreshold(symbol('nc_lm_continue_threshold'));
    snapshot := TSnapshot(symbol('nc_lm_snapshot_v1')); measure := TMeasure(symbol('nc_lm_measure_v1'));
    path := UTF8Encode(ParamStr(2)); h := create_model(PAnsiChar(path),1,@err[0],Length(err));
    if h=nil then raise Exception.Create(StrPas(@err[0]));
    inputs := TStringList.Create;
    try
        inputs.LoadFromFile(ParamStr(3));
        if inputs.Count<>530 then raise Exception.Create('expected 530 ordered public requests');
        rounds := StrToIntDef(ParamStr(4),1); if rounds<1 then Halt(2);
        measure(1);
        for r := 1 to rounds do begin
            for i := 0 to inputs.Count-1 do begin
                line:=inputs[i]; a:=Pos(#9,line); b:=Pos(#9,line,a+1);
                cutoff:=StrToFloat(Copy(line,1,a-1)); ctx:=utf16hex(Copy(line,a+1,b-a-1)); prefix:=utf16hex(Copy(line,b+1,MaxInt));
                if Odd(i+r) then begin invoke(False,ctx,prefix,cutoff,old); invoke(True,ctx,prefix,cutoff,early); end
                else begin invoke(True,ctx,prefix,cutoff,early); invoke(False,ctx,prefix,cutoff,old); end;
                accepted:=compare(old,early,cutoff); Inc(retained[accepted]);
                if early.count > old.count then raise Exception.Create('threshold grew continuation');
            end;
            WriteLn('round=',r,' cases=',inputs.Count,' graphs_old=',graphs[False],' graphs_new=',graphs[True],
                ' old_ms=',millis[False],' new_ms=',millis[True]);
            graphs[False]:=0; graphs[True]:=0; millis[False]:=0; millis[True]:=0;
        end;
        prefix := '輸入'; ctx := '測試'; invoke(False,ctx,prefix,0,old); boundary_single(old);
        prefix := utf16hex('d840dc00'); ctx := StringOfChar('人',600); invoke(False,ctx,prefix,0.70,old);
        invoke(True,ctx,prefix,0.70,early); compare(old,early,0.70);
        prefix:=StringOfChar('字',600); invoke(True,'',prefix,0.70,early); invoke(False,'',prefix,0.70,old);
        if (old.count<>-1) or (early.count<>-1) then raise Exception.Create('overlong prefix accepted');
        for i:=0 to 3 do WriteLn('retained_',i,'=',retained[i]);
        WriteLn('comparisons=',compared);
    finally
        inputs.Free; destroy(h); UnloadLibrary(module);
    end;
end.
