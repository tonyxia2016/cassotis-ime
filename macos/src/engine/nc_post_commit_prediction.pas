unit nc_post_commit_prediction;

{$mode delphiunicode}
{$H+}

interface

uses nc_types, nc_dictionary_intf;

type
    TncPostCommitPrediction = class
    private
        FToken, FEpoch, FSequence: QWord;
        FPath, FExpected: string;
        FItems: TncLongOneKeyCompletionList;
        FAppend: Boolean;
    public
        procedure Clear;
        procedure Cancel(const action: TncPredictionAction);
        procedure BeginCommit(const text, path: string; var output: TncEngineResult);
        function Matches(const token: QWord): Boolean;
        procedure Observe(const action: TncPredictionAction; dictionary: TncDictionaryProvider;
            var output: TncEngineResult);
        procedure Choose(const action: TncPredictionAction; var output: TncEngineResult);
        property AwaitingAppend: Boolean read FAppend;
    end;

implementation

uses SysUtils;

// The sequence belongs to the service thread. Give each fresh helper or
// keyboard process a fresh starting point, including after an uncertain reply.
procedure arc4random_buf(buffer: Pointer; size: SizeUInt); cdecl; external 'c';
var LastToken: QWord = 0;

function NewToken: QWord;
begin
    if LastToken = 0 then
    begin
        arc4random_buf(@LastToken, SizeOf(LastToken));
        LastToken := LastToken and $3FFFFFFFFFFFFFFF;
    end;
    Inc(LastToken);
    Result := LastToken;
end;

function TailPath(const path: string): string;
var i, boundaries: Integer;
begin
    boundaries := 0;
    for i := Length(path) downto 1 do
        if path[i] = #3 then
        begin
            Inc(boundaries);
            if boundaries = 3 then Exit(Copy(path, i + 1, MaxInt));
        end;
    Result := path;
end;

function HanLength(const text: string): Integer;
var i: Integer; cp, low: Cardinal;
begin
    Result := 0;
    i := 1;
    while i <= Length(text) do
    begin
        cp := Ord(text[i]);
        Inc(i);
        if (cp >= $D800) and (cp <= $DBFF) then
        begin
            if i > Length(text) then Exit(-1);
            low := Ord(text[i]);
            if (low < $DC00) or (low > $DFFF) then Exit(-1);
            cp := $10000 + ((cp - $D800) shl 10) + low - $DC00;
            Inc(i);
        end;
        if not ((cp = $3007) or ((cp >= $3400) and (cp <= $4DBF)) or
            ((cp >= $4E00) and (cp <= $9FFF)) or ((cp >= $F900) and (cp <= $FAFF)) or
            ((cp >= $20000) and (cp <= $2A6DF)) or ((cp >= $2A700) and (cp <= $2EE5F)) or
            ((cp >= $2F800) and (cp <= $2FA1F)) or ((cp >= $30000) and (cp <= $3347F))) then Exit(-1);
        Inc(Result);
    end;
end;

function ValidPath(const path, text: string): Boolean;
begin
    Result := (path <> '') and (path[1] <> #3) and (path[Length(path)] <> #3) and
        (Pos(#3#3, path) = 0) and (StringReplace(path, #3, '', [rfReplaceAll]) = text);
end;

procedure TncPostCommitPrediction.Clear;
begin
    FToken := 0;
    FEpoch := 0;
    FSequence := 0;
    FExpected := '';
    FPath := '';
    FItems := nil;
    FAppend := False;
end;

function TncPostCommitPrediction.Matches(const token: QWord): Boolean;
begin
    Result := (token <> 0) and (token = FToken);
end;

procedure TncPostCommitPrediction.Cancel(const action: TncPredictionAction);
begin
    if Matches(action.token) and ((FEpoch = 0) or
        ((FEpoch = action.epoch) and (action.sequence >= FSequence))) then Clear;
end;

procedure TncPostCommitPrediction.BeginCommit(const text, path: string;
    var output: TncEngineResult);
begin
    Clear;
    if not ValidPath(path, text) or (HanLength(text) <= 0) then Exit;
    FToken := NewToken;
    FExpected := text;
    FPath := TailPath(path);
    output.prediction_mode := pm_commit;
    output.prediction_token := FToken;
end;

procedure TncPostCommitPrediction.Observe(const action: TncPredictionAction;
    dictionary: TncDictionaryProvider; var output: TncEngineResult);
var anchor: string; rows: TncLongOneKeyCompletionList;
    row, existing: TncLongOneKeyCompletion; i, cut: Integer; duplicate: Boolean;
begin
    if not Matches(action.token) or (FExpected = '') or (dictionary = nil) or
        ((FEpoch <> 0) and ((FEpoch <> action.epoch) or (FSequence <> action.sequence))) or
        (Copy(action.text, Length(action.text)-Length(FExpected)+1, MaxInt) <> FExpected) then Exit;
    FEpoch := action.epoch;
    FSequence := action.sequence;
    FExpected := '';
    FAppend := False;
    anchor := FPath;
    repeat
        dictionary.lookup_post_commit_candidates(anchor, rows);
        for row in rows do
        begin
            if (row.evidence < 560) or (row.source_count < 5) or
                not (HanLength(row.suffix_text) in [2..6]) or
                (Trim(row.suffix_pinyin) = '') or not ValidPath(row.suffix_path, row.suffix_text) then Continue;
            duplicate := False;
            for existing in FItems do
                if existing.suffix_text = row.suffix_text then duplicate := True;
            if duplicate then Continue;
            SetLength(FItems, Length(FItems) + 1);
            FItems[High(FItems)] := row;
            if Length(FItems) = 5 then Break;
        end;
        cut := Pos(#3, anchor);
        if (cut = 0) or (Length(FItems) = 5) then Break;
        Delete(anchor, 1, cut);
    until False;
    output.handled := True;
    if Length(FItems) = 0 then begin Clear; Exit; end;
    output.prediction_mode := pm_list;
    output.prediction_token := FToken;
    output.candidate_revision := FToken;
    output.page_count := 1;
    output.selected_index := -1;
    SetLength(output.candidates, Length(FItems));
    for i := 0 to High(FItems) do output.candidates[i].text := FItems[i].suffix_text;
    SetLength(output.candidate_pages, 1);
    output.candidate_pages[0].candidates := Copy(output.candidates);
end;

procedure TncPostCommitPrediction.Choose(const action: TncPredictionAction;
    var output: TncEngineResult);
var item: TncLongOneKeyCompletion;
begin
    if not Matches(action.token) or (action.revision <> FToken) or
        (FEpoch <> action.epoch) or (action.sequence <= FSequence) or
        (action.slot < 0) or (action.slot >= Length(FItems)) then Exit;
    item := FItems[action.slot];
    if item.suffix_text <> action.text then Exit;
    FItems := nil;
    FPath := TailPath(FPath + #3 + item.suffix_path);
    FSequence := action.sequence;
    FExpected := item.suffix_text;
    FAppend := True;
    FToken := NewToken;
    output.handled := True;
    output.commit_text := FExpected;
    output.prediction_mode := pm_append;
    output.prediction_token := FToken;
    output.candidate_revision := FToken;
end;

end.
