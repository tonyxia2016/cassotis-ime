unit nc_local_completion_host;

{$codepage utf8}
{$mode delphiunicode}
{$H+}

// Tab continuation uses the same character LM as selection and correction.
// Results return through the service's context/generation checked polling path.
interface
uses SysUtils, Classes, SyncObjs, nc_platform_compat, nc_engine_intf, nc_char_lm, nc_types, nc_lm_trace, nc_lm_work;

const c_nc_local_completion_result_timeout_ms = 80;
type
    TncLocalCompletionHost = class;
    TncLocalCompletionTask = record
        // Capture the script with the request, so a queued task cannot adopt
        // a later settings change while the worker is scoring it.
        dictionary_variant: TncDictionaryVariant;
        context_id, context_instance_id, generation_id: QWord;
        trace: TncLmTraceId;
        job: IncLmJob;
        request: TncLongNeuralCompletionRequest;
    end;
    TncLocalCompletionFinished = record
        task: TncLocalCompletionTask;
        accepted: Boolean;
        completion_result: TncLongNeuralCompletionResult;
    end;
    TncLocalCompletionWorker = class(TThread)
    private FOwner: TncLocalCompletionHost;
    protected procedure Execute; override;
    public
        constructor Create(const owner: TncLocalCompletionHost);
        procedure DetachOwner;
    end;
    TncLocalCompletionHost = class
    private
        FLock: TCriticalSection;
        FWakeup: TEvent;
        FWorker: TncLocalCompletionWorker;
        FMailbox: TncLmMailbox<TncLocalCompletionTask,TncLocalCompletionFinished>;
        FResultTimeoutMs: QWord;
        FCharLm: IncCharLm;
        function RunTask(const task: TncLocalCompletionTask;
            out completion_result: TncLongNeuralCompletionResult): Boolean;
        procedure ExecuteTask(const task: TncLocalCompletionTask);
        procedure WorkerExecute;
    public
        constructor Create(const result_timeout_ms: QWord = c_nc_local_completion_result_timeout_ms);
        destructor Destroy; override;
        function Enqueue(const task: TncLocalCompletionTask): Boolean;
        function TryPopFinishedFor(instance, sequence: QWord; out finished: TncLocalCompletionFinished; out outcome: TncLmOutcome): Boolean;
        procedure Invalidate(instance: QWord);
        procedure Clear;
        procedure SetCharLm(const model: IncCharLm);
        function Ready: Boolean;
    end;

implementation
uses nc_pinyin_parser, nc_char_lm_traditional;

constructor TncLocalCompletionWorker.Create(
    const owner: TncLocalCompletionHost);
begin
    inherited Create(True);
    FreeOnTerminate := False;
    Priority := tpLower;
    FOwner := owner;
end;

procedure TncLocalCompletionWorker.DetachOwner;
begin
    FOwner := nil;
end;

procedure TncLocalCompletionWorker.Execute;
var
    owner: TncLocalCompletionHost;
begin
    owner := FOwner;
    if owner <> nil then
        owner.WorkerExecute;
end;

constructor TncLocalCompletionHost.Create(const result_timeout_ms: QWord);
begin
    inherited Create;
    FLock := TCriticalSection.Create;
    FMailbox := TncLmMailbox<TncLocalCompletionTask,TncLocalCompletionFinished>.Create;
    FWakeup := TEvent.Create(nil, False, False, '');
    FResultTimeoutMs := result_timeout_ms;
    {$IFNDEF CASSOTIS_FIXED_LM_WORK}
    FWorker := TncLocalCompletionWorker.Create(Self);
    FWorker.Start;
    {$ENDIF}
end;

destructor TncLocalCompletionHost.Destroy;
begin
    if FWorker <> nil then
    begin
        FMailbox.Clear;
        FWorker.Terminate;
        FWakeup.SetEvent;
        FWorker.WaitFor;
        FWorker.DetachOwner;
        FWorker.Free;
    end;
    FCharLm := nil;
    FMailbox.Free;
    FWakeup.Free;
    FLock.Free;
    inherited Destroy;
end;

// A tail word's first replace_units syllables are exactly the last typed
// syllables (the word does not lengthen a syllable that may still be typed).
function tail_reread_is_exact(const query_syllables, word_pinyin, word_text: string;
    const replace_units: Integer): Boolean;
var
    typed: TArray<string>;
    parsed: TncPinyinParseResult;
    parser: TncPinyinParser;
    idx: Integer;
begin
    Result := False;
    typed := query_syllables.Split([''''], TStringSplitOptions.ExcludeEmpty);
    if (replace_units < 1) or (replace_units > Length(typed)) then
        Exit;
    parser := TncPinyinParser.create;
    try
        parsed := parser.parse(LowerCase(StringReplace(StringReplace(word_pinyin,
            #3, '', [rfReplaceAll]), '''', '', [rfReplaceAll])));
    finally
        parser.Free;
    end;
    if Length(parsed) <> nc_char_lm_code_point_count(word_text) then
        Exit;
    for idx := 0 to replace_units - 1 do
        if not SameText(parsed[idx].text, typed[Length(typed) - replace_units + idx]) then
            Exit;
    Result := True;
end;

function TncLocalCompletionHost.RunTask(const task: TncLocalCompletionTask;
    out completion_result: TncLongNeuralCompletionResult): Boolean;
var
    started_at: UInt64;
    char_lm: IncCharLm;
    candidates: TArray<TncCharLmContinuation>;
    sources: TArray<Integer>;
    item, chosen: TncCharLmContinuation;
    base, next_char: string;
    idx, best: Integer;
    probability: Double;
begin
    Result := False;
    completion_result := Default(TncLongNeuralCompletionResult);
    FLock.Acquire;
    try
        char_lm := FCharLm;
    finally
        FLock.Release;
    end;
    if char_lm = nil then
        Exit;
    if task.dictionary_variant = dv_traditional then
        char_lm := nc_traditional_char_lm(char_lm);
    started_at := nc_monotonic_tick_ms;
    // The engine's tail and next words stay on the result, so reports see
    // them and the chosen one can be returned with its reading.
    completion_result.candidates := Copy(task.request.tail_candidates);
    for idx := 0 to High(completion_result.candidates) do
    begin
        case completion_result.candidates[idx].base_rank of
            1: base := task.request.top1_text;
            2: base := task.request.top2_text;
        else
            Continue;
        end;
        if (base = '') or (completion_result.candidates[idx].suffix_text = '') or
            (completion_result.candidates[idx].replace_units < 0) or
            (completion_result.candidates[idx].replace_units >= Length(base)) then
            Continue;
        item := Default(TncCharLmContinuation);
        item.base_text := Copy(base, 1, Length(base) -
            completion_result.candidates[idx].replace_units);
        item.suffix_text := completion_result.candidates[idx].suffix_text;
        item.full_base_text := base;
        item.base_rank := completion_result.candidates[idx].base_rank;
        item.replace_units := completion_result.candidates[idx].replace_units;
        item.tail_rank := completion_result.candidates[idx].tail_rank;
        item.exact_reread := tail_reread_is_exact(task.request.query_syllables,
            completion_result.candidates[idx].suffix_pinyin_path,
            item.suffix_text, item.replace_units);
        candidates := candidates + [item];
        sources := sources + [idx];
    end;
    if ((Length(candidates) = 0) and (task.request.top1_text = '')) or
        not nc_char_lm_choose_continuation(char_lm, task.request.context_text,
        candidates, task.request.phonetic_only,
        [task.request.top1_text, task.request.top2_text], chosen, best, probability) then
        Exit;
    completion_result.confidence := probability;
    if probability < c_char_lm_tab_min_probability then
        Exit;
    if best < 0 then
    begin
        // An LM next character: the engine reads it and checks the re-read
        // typed tail before showing it.
        next_char := Copy(chosen.suffix_text, chosen.replace_units + 1, MaxInt);
        completion_result.suffix_text := chosen.suffix_text;
        completion_result.suffix_path := next_char;
        if chosen.replace_units > 0 then
            completion_result.suffix_path := Copy(chosen.suffix_text, 1,
                chosen.replace_units) + #3 + next_char;
        completion_result.base_rank := chosen.base_rank;
        completion_result.replace_units := chosen.replace_units;
        completion_result.lm_next := True;
    end
    else
    begin
        idx := sources[best];
        completion_result.suffix_text := completion_result.candidates[idx].suffix_text;
        completion_result.suffix_pinyin_path := completion_result.candidates[idx].suffix_pinyin_path;
        completion_result.suffix_path := completion_result.candidates[idx].suffix_path;
        completion_result.base_rank := completion_result.candidates[idx].base_rank;
        completion_result.replace_units := completion_result.candidates[idx].replace_units;
    end;
    // The LM's confident continuation follows, so that a word is not cut after
    // its first character; the engine reads it from the dictionary.
    if nc_lm_cancelled then Exit;
    if chosen.lm_next then
        completion_result.extension := nc_char_lm_extend_continuation(char_lm,
            task.request.context_text, chosen.base_text + chosen.suffix_text,
            c_char_lm_tab_extend_lm_next_probability)
    else
        completion_result.extension := nc_char_lm_extend_continuation(char_lm,
            task.request.context_text, chosen.base_text + chosen.suffix_text,
            c_char_lm_tab_extend_word_probability);
    Result := (FResultTimeoutMs = 0) or
        (nc_monotonic_tick_ms - started_at <= FResultTimeoutMs);
end;

procedure TncLocalCompletionHost.ExecuteTask(const task: TncLocalCompletionTask);
var finished: TncLocalCompletionFinished; outcome: TncLmOutcome; saved_flag: PLongInt;
    saved_trace: TncLmTraceId;
begin
    finished := Default(TncLocalCompletionFinished);
    finished.task := task;
    outcome := lm_unchanged;
    saved_flag := nc_lm_flag;
    saved_trace := nc_lm_current;
    if nc_lm_cancel_background then nc_lm_flag := task.job.Flag;
    if nc_lm_tracing then begin nc_lm_current := task.trace; nc_lm_event(task.trace, 'start'); end;
    try
        try
            if not nc_lm_cancelled then
                finished.accepted := RunTask(task, finished.completion_result);
            if nc_lm_cancelled then outcome := lm_replaced
            else if finished.accepted then outcome := lm_success;
        except
            outcome := lm_failed;
            finished.accepted := False;
        end;
        FMailbox.Finish(task.job, finished, outcome);
        if nc_lm_tracing then nc_lm_event(task.trace, 'finish', Ord(outcome));
    finally
        nc_lm_flag := saved_flag;
        nc_lm_current := saved_trace;
    end;
end;

procedure TncLocalCompletionHost.WorkerExecute;
var task: TncLocalCompletionTask;
begin
    while not FWorker.Terminated do begin
        if FMailbox.Claim(task) then ExecuteTask(task)
        else FWakeup.WaitFor(250);
    end;
end;

function TncLocalCompletionHost.Enqueue(const task: TncLocalCompletionTask): Boolean;
{$IFDEF CASSOTIS_FIXED_LM_WORK}
var claimed: TncLocalCompletionTask;
{$ENDIF}
begin
    Result := (task.job <> nil) and (task.context_id <> 0) and (task.request.query_prefix <> '') and
        (task.request.top1_anchor_path <> '');
    if not Result then Exit;
    FLock.Acquire;
    try Result := FCharLm <> nil; finally FLock.Release; end;
    if not Result then Exit;
    FMailbox.Put(task.job, task);
    {$IFDEF CASSOTIS_FIXED_LM_WORK}
    if FMailbox.Claim(claimed) then ExecuteTask(claimed);
    {$ELSE}
    FWakeup.SetEvent;
    {$ENDIF}
end;

function TncLocalCompletionHost.TryPopFinishedFor(instance, sequence: QWord;
    out finished: TncLocalCompletionFinished; out outcome: TncLmOutcome): Boolean;
begin
    Result := FMailbox.Take(instance, sequence, finished, outcome);
end;

procedure TncLocalCompletionHost.Invalidate(instance: QWord);
begin
    FMailbox.Invalidate(instance);
end;

procedure TncLocalCompletionHost.Clear;
begin
    FMailbox.Clear;
end;

procedure TncLocalCompletionHost.SetCharLm(const model: IncCharLm);
begin
    FLock.Acquire;
    try
        FCharLm := model;
    finally
        FLock.Release;
    end;
end;

function TncLocalCompletionHost.Ready: Boolean;
var model: IncCharLm;
begin
    FLock.Acquire;
    try model := FCharLm; finally FLock.Release; end;
    Result := (model <> nil) and model.char_lm_ready;
end;

end.
