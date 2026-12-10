unit nc_engine_service;

{$codepage utf8}
{$mode delphiunicode}
{$H+}

interface

uses
    nc_types,
    nc_cache_policy,
    nc_engine_contract,
    nc_engine_context,
    nc_engine_intf,
    nc_dictionary_sqlite,
    nc_user_dictionary,
    nc_lm_repair_host, nc_char_lm_host,
    nc_pinyin_input_diagnostics,
    nc_local_completion_host,
    nc_char_lm, nc_one_key_rerank_host, nc_lm_work, nc_lm_trace;

const
    c_engine_error_unknown_context = 1;
    c_engine_error_stale_generation = 2;
    c_engine_error_not_implemented = 3;
    c_engine_error_dictionary_unavailable = 4;
    c_engine_error_dictionary_query = 5;

type
    TncEngineService = class(TncEngineCore)
    private
        FContexts: TncEngineContextRegistry;
        FTraceService, FTraceKey: QWord;
        FEngine: TncEngine;
        FInputDiagnostics: TncPinyinInputDiagnostics;
        FStateStore: TncUserDictionary;
        FState: TncEngineState;
        FConfig: TncEngineConfig;
        FLmRepair: IncLongLocalRepair;
        // The objects behind FLmRepair and FCharLm (those references own them).
        FLmRepairHost: TncLmRepairHost;
        FCharLmHost: TncCharLmHost;
        // 1 while a poll reruns candidates with the character LM (atomic).
        FCharLmPassRunning: Integer;
        // Registration, the latched edit and the transition to running share this lock.
        FPollLock: TRTLCriticalSection;
        FPollJob: IncLmJob;
        FRetryPoll: Boolean;
        FPollTrace: TncLmTraceId;
        // While ProcessKey runs a key with the model held back (char_lm_deferred):
        // the key's Tab completion tasks then wait for the poll that ranks with it.
        FDeferringKey: Boolean;
        FLocalCompletionHost: TncLocalCompletionHost;
        FCharLm: IncCharLm;
        FOneKeyRerankHost: TncOneKeyRerankHost;
        FLoadedContextId: QWord;
        FDictionaryError: string;
        procedure Initialize(const dictionary_path: string;
            const traditional_dictionary_path: string;
            const user_dictionary_path: string);
        procedure InvalidateWork(const context: TncEngineContext);
        function PrepareContext(const context_id: QWord;
            const generation_id: QWord; out context: TncEngineContext): Cardinal;
        procedure ApplyStateToConfig(const state: TncEngineState;
            var config: TncEngineConfig);
        function PersistentStateChanged(const old_state: TncEngineState;
            const new_state: TncEngineState): Boolean;
        function SavePersistentState(const state: TncEngineState): Boolean;
        procedure SyncStateFromEngine;
        procedure SetEngineLeftContext(const context: TncEngineContext);
        function ActivateContext(const context: TncEngineContext): Boolean;
        function KeyEventToVirtualKey(const key_event: TncKeyEvent;
            out key_code: Word; out key_state: TncKeyState): Boolean;
        procedure SyncContext(const context: TncEngineContext);
        procedure NormalizeCandidates(var candidates: TncCandidateList;
            const query: string);
        procedure PopulateResult(const context: TncEngineContext;
            var engine_result: TncEngineResult);
        function QueueLongNeuralCompletion(
            const context: TncEngineContext): Boolean;
        function QueueOneKeyRerank(const context: TncEngineContext): Boolean;
        function RemoveCandidate(const context: TncEngineContext;
            const candidate_index: Integer): Boolean;
        function ProcessKeyCore(const context_id: QWord; const generation_id: QWord;
            const key_event: TncKeyEvent): TncEngineResult;
        procedure SuspendCharLm(const value: Boolean);
    public
        constructor Create; overload;
        constructor Create(const dictionary_path: string); overload;
        constructor Create(const dictionary_path: string;
            const user_dictionary_path: string); overload;
        constructor Create(const dictionary_path: string;
            const traditional_dictionary_path: string;
            const user_dictionary_path: string); overload;
        destructor Destroy; override;
        function CreateContext(const context_id: QWord): Boolean; override;
        function DestroyContext(const context_id: QWord): Boolean; override;
        function ResetContext(const context_id: QWord;
            const generation_id: QWord): Boolean; override;
        function SetActive(const context_id: QWord; const active: Boolean;
            const generation_id: QWord): Boolean; override;
        function SetSurrounding(const context_id: QWord; const text: string;
            const cursor_offset: Integer; const generation_id: QWord; const reported: Boolean = True): Boolean;
            override;
        procedure EnablePrediction(const context_id: QWord); override;
        function PredictionAction(const context_id, generation_id: QWord;
            operation: TncPredictionOperation; const action: TncPredictionAction): TncEngineResult; override;
        function GetState(out state: TncEngineState): Boolean; override;
        function SetState(const state: TncEngineState): Boolean; override;
        function ClearUserDictionary: Boolean; override;
        function UserDataChanged: Boolean; override;
        function ImportUserWords(const path: string; out entries, imported: Integer): Boolean; override;
        function ProcessKey(const context_id: QWord; const generation_id: QWord;
            const key_event: TncKeyEvent): TncEngineResult; override;
        function PollResult(const context_id: QWord;
            const generation_id: QWord): TncEngineResult; override;
        function RemoveCandidateVerified(const context_id, generation_id: QWord;
            const candidate_index: Integer; const expected_query, expected_text,
            expected_comment: string): TncEngineResult; override;
        function CandidateActionVerified(const context_id, generation_id,
            revision: QWord; const page_index, candidate_index: Integer;
            const remove: Boolean; const expected_query, expected_text,
            expected_comment: string): TncEngineResult; override;
        function CandidatePagesVerified(const context_id, generation_id,
            revision: QWord; const first_page, page_count: Integer): TncEngineResult; override;
        function ContextCount: Integer;
        procedure ClearContexts;
        // Answers a host memory warning: every cache it drops can be rebuilt.
        procedure TrimMemory(const level: Integer);
        procedure CacheCensus(const sink: TncCensusSink);
        { The character LM and the repair that shares it: 1 when both are ready,
          0 while they load, -1 when there is none (off, missing or failed).
          Starts the character LM's load, which otherwise waits for its first
          use, and waits up to timeout_ms for an answer other than 0. }
        function ModelState(const timeout_ms: Integer): Integer;
        // Why ModelState is -1.
        function ModelError: string;
        { From any thread: a poll that is rerunning candidates with the
          character LM (char_lm_deferred) skips the model calls it has not
          made yet and returns soon; a key waiting behind it starts sooner. }
        function InterruptCharLmPass: Boolean;
        // Register before dispatch so an arriving edit can interrupt this
        // poll even before its model pass starts. A foreign edit requests a retry.
        function RegisterPoll: QWord;
        procedure EndPoll(ticket: QWord);
        function InterruptPoll(ticket: QWord; other_context: Boolean): Boolean;
        function DictionaryReady: Boolean;
        function UserDictionaryReady: Boolean;
        function RemoveUserCandidate(const context_id: QWord;
            const generation_id: QWord;
            const candidate_index: Integer): Boolean;
        property DictionaryError: string read FDictionaryError;
    end;

implementation

uses
    nc_custom_phrases,
    SysUtils,
    nc_config,
    nc_platform_compat,
    nc_runtime_paths,
    nc_shortcut;

constructor TncEngineService.Create;
begin
    inherited Create;
    Initialize('', '', '');
end;

constructor TncEngineService.Create(const dictionary_path: string);
begin
    inherited Create;
    Initialize(dictionary_path, get_default_dictionary_path_traditional, '');
end;

constructor TncEngineService.Create(const dictionary_path: string;
    const user_dictionary_path: string);
begin
    inherited Create;
    Initialize(dictionary_path, get_default_dictionary_path_traditional,
        user_dictionary_path);
end;

constructor TncEngineService.Create(const dictionary_path: string;
    const traditional_dictionary_path: string;
    const user_dictionary_path: string);
begin
    inherited Create;
    Initialize(dictionary_path, traditional_dictionary_path,
        user_dictionary_path);
end;

procedure TncEngineService.Initialize(const dictionary_path: string;
    const traditional_dictionary_path: string;
    const user_dictionary_path: string);
var
    provider: TncSqliteDictionary;
    active_dictionary_path: string;
    runtime_directory: string;
    char_lm_host: TncCharLmHost;
begin
    InitCriticalSection(FPollLock);
    if nc_lm_tracing then FTraceService := nc_lm_next_id;
    FContexts := TncEngineContextRegistry.Create;
    FEngine := nil;
    FInputDiagnostics := TncPinyinInputDiagnostics.Create;
    FStateStore := nil;
    FLmRepair := nil;
    FLocalCompletionHost := nil;
    FLoadedContextId := c_invalid_context_id;
    FDictionaryError := '';
    nc_initialize_engine_state(FState);

    if user_dictionary_path <> '' then
    begin
        FStateStore := TncUserDictionary.Create(user_dictionary_path);
        if not FStateStore.Open then
        begin
            FDictionaryError := 'user dictionary open failed: ' +
                FStateStore.ErrorMessage;
            FreeAndNil(FStateStore);
        end
        else if not FStateStore.LoadEngineState(FState) then
            FDictionaryError := 'user state load failed: ' +
                FStateStore.ErrorMessage;
    end;

    FConfig := nc_default_engine_config;
    ApplyStateToConfig(FState, FConfig);
    FEngine := TncEngine.Create(FConfig, False, True, False);
    FEngine.configure_dictionary_paths(dictionary_path,
        traditional_dictionary_path, user_dictionary_path);

    if (dictionary_path = '') and (traditional_dictionary_path = '') and
        (user_dictionary_path = '') then
        Exit;

    if FState.dictionary_variant = dv_traditional then
        active_dictionary_path := traditional_dictionary_path
    else
        active_dictionary_path := dictionary_path;

    provider := TncSqliteDictionary.Create(active_dictionary_path,
        user_dictionary_path);
    if not provider.Open then
    begin
        provider.Free;
        if FDictionaryError = '' then
            FDictionaryError := 'unable to open dictionary database';
        Exit;
    end;
    if (active_dictionary_path <> '') and not provider.base_ready then
    begin
        provider.Free;
        if FDictionaryError = '' then
            FDictionaryError := 'unable to open base dictionary: ' +
                active_dictionary_path;
        Exit;
    end;

    FEngine.set_dictionary_provider(provider);
    FEngine.prewarm_dictionary_caches;
    {$IFDEF CASSOTIS_EMBEDDED}
    // The host's resource directory holds char_lm/ (Core ML, linked in).
    if not g_char_lm_enabled then
        Exit;
    runtime_directory := nc_module_directory;
    {$ELSE}
    runtime_directory := ExtractFileDir(ParamStr(0));
    {$ENDIF}
    FLmRepairHost := TncLmRepairHost.Create(
        runtime_directory, True);
    FLmRepair := FLmRepairHost;
    FEngine.set_long_local_repair(FLmRepair);
    {$IFDEF CASSOTIS_FIXED_LM_WORK}
    g_deterministic_search := True;
    char_lm_host := TncCharLmHost.Create(runtime_directory, True, 0, 0);
    {$ELSE}
    char_lm_host := TncCharLmHost.Create(runtime_directory, True);
    {$ENDIF}
    FCharLmHost := char_lm_host;
    FCharLm := char_lm_host;
    FEngine.set_char_lm(FCharLm, True, True);
    {$IFDEF CASSOTIS_EMBEDDED}
    if not g_char_lm_async then
        Exit;
    {$ENDIF}
    {$IFDEF CASSOTIS_FIXED_LM_WORK}
    FLocalCompletionHost := TncLocalCompletionHost.Create(0);
    {$ELSE}
    FLocalCompletionHost := TncLocalCompletionHost.Create;
    {$ENDIF}
    FLocalCompletionHost.SetCharLm(char_lm_host.background_view);
    FOneKeyRerankHost := TncOneKeyRerankHost.Create(char_lm_host.background_view);
end;

procedure TncEngineService.TrimMemory(const level: Integer);
begin
    if FEngine <> nil then
        FEngine.trim_memory(level);
end;

procedure TncEngineService.CacheCensus(const sink: TncCensusSink);
begin
    if FEngine <> nil then
        FEngine.cache_census(sink);
end;

function TncEngineService.ModelState(const timeout_ms: Integer): Integer;
var
    started: QWord;
    char_lm: Integer;
begin
    if (FCharLmHost = nil) or (FLmRepairHost = nil) then
        Exit(-1);
    started := GetTickCount64;
    repeat
        char_lm := FCharLmHost.model_state;
        if (char_lm < 0) or (FLmRepairHost.last_error <> '') then
            Exit(-1);
        if (char_lm = 1) and FLmRepairHost.loaded then
            Exit(1);
        if (timeout_ms <= 0) or (GetTickCount64 - started >= QWord(timeout_ms)) then
            Exit(0);
        Sleep(10);
    until False;
end;

function TncEngineService.ModelError: string;
begin
    if (FCharLmHost = nil) or (FLmRepairHost = nil) then
        Exit('no character LM (char_lm off)');
    if FCharLmHost.model_state < 0 then
        Exit('character LM: ' + FCharLmHost.last_error);
    Result := FLmRepairHost.last_error;
    if Result <> '' then
        Result := 'repair: ' + Result;
end;

destructor TncEngineService.Destroy;
begin
    FOneKeyRerankHost.Free;
    FLocalCompletionHost.Free;
    FEngine.Free;
    FInputDiagnostics.Free;
    FLmRepair := nil;
    FCharLm := nil;
    FLmRepairHost := nil;
    FCharLmHost := nil;
    FStateStore.Free;
    FContexts.Free;
    FPollJob := nil;
    DoneCriticalSection(FPollLock);
    inherited Destroy;
end;

procedure TncEngineService.ApplyStateToConfig(const state: TncEngineState;
    var config: TncEngineConfig);
begin
    config.input_mode := state.input_mode;
    config.dictionary_variant := state.dictionary_variant;
    config.pinyin_input_scheme := state.pinyin_scheme;
    config.fuzzy_pinyin_enabled := state.fuzzy_pinyin_enabled;
    config.fuzzy_pinyin_rules := state.fuzzy_pinyin_rules;
    config.full_width_mode := state.full_width_mode;
    config.punctuation_full_width := state.punctuation_full_width;
    config.decimal_period_after_digit := state.decimal_period_after_digit;
    config.punctuation_ascii_symbols := nc_normalize_punctuation_ascii_symbols(state.punctuation_ascii_symbols);
    config.auto_english := state.auto_english;
    config.custom_phrases := Copy(state.custom_phrases);
    config.candidate_page_size := state.candidate_page_size;
    config.candidate_expand_on_paging := state.candidate_expand_on_paging;
    config.candidate_page_key_scheme :=
        state.candidate_page_key_scheme;
    config.one_key_completion_key := state.one_key_completion_key;
    config.debug_mode := state.debug_mode;
    config.shortcuts := state.shortcuts;
end;

function TncEngineService.PersistentStateChanged(
    const old_state: TncEngineState;
    const new_state: TncEngineState): Boolean;
begin
    Result :=
        (old_state.dictionary_variant <> new_state.dictionary_variant) or
        (old_state.pinyin_scheme <> new_state.pinyin_scheme) or
        (old_state.fuzzy_pinyin_enabled <>
        new_state.fuzzy_pinyin_enabled) or
        (old_state.fuzzy_pinyin_rules <> new_state.fuzzy_pinyin_rules) or
        (old_state.full_width_mode <> new_state.full_width_mode) or
        (old_state.punctuation_full_width <>
        new_state.punctuation_full_width) or
        (old_state.decimal_period_after_digit <> new_state.decimal_period_after_digit) or
        (old_state.punctuation_ascii_symbols <> new_state.punctuation_ascii_symbols) or
        (old_state.prediction_enabled <> new_state.prediction_enabled) or
        (old_state.prediction_preference_set <> new_state.prediction_preference_set) or
        (old_state.auto_english <> new_state.auto_english) or
        not nc_custom_phrases_equal(old_state.custom_phrases, new_state.custom_phrases) or
        (old_state.candidate_page_size <>
        new_state.candidate_page_size) or
        (old_state.candidate_expand_on_paging <>
        new_state.candidate_expand_on_paging) or
        (old_state.candidate_page_key_scheme <>
        new_state.candidate_page_key_scheme) or
        (old_state.one_key_completion_key <>
        new_state.one_key_completion_key) or
        (old_state.debug_mode <> new_state.debug_mode) or
        (not nc_shortcut_equal(old_state.shortcuts.input_mode_toggle,
        new_state.shortcuts.input_mode_toggle)) or
        (not nc_shortcut_equal(old_state.shortcuts.punctuation_toggle,
        new_state.shortcuts.punctuation_toggle)) or
        (not nc_shortcut_equal(
        old_state.shortcuts.dictionary_variant_toggle,
        new_state.shortcuts.dictionary_variant_toggle)) or
        (not nc_shortcut_equal(old_state.shortcuts.full_width_toggle,
        new_state.shortcuts.full_width_toggle)) or
        (not nc_shortcut_equal(old_state.shortcuts.open_settings,
        new_state.shortcuts.open_settings));
end;

function TncEngineService.SavePersistentState(
    const state: TncEngineState): Boolean;
begin
    Result := True;
    if FStateStore = nil then
        Exit;
    Result := FStateStore.SaveEngineState(state,
        not nc_custom_phrases_equal(FState.custom_phrases, state.custom_phrases));
    if not Result then
        FDictionaryError := FStateStore.ErrorMessage;
end;

procedure TncEngineService.SyncStateFromEngine;
var
    next_state: TncEngineState;
    engine_config: TncEngineConfig;
begin
    if FEngine = nil then
        Exit;
    engine_config := FEngine.Config;
    next_state := FState;
    next_state.input_mode := engine_config.input_mode;
    next_state.dictionary_variant := engine_config.dictionary_variant;
    next_state.pinyin_scheme := engine_config.pinyin_input_scheme;
    next_state.fuzzy_pinyin_enabled := engine_config.fuzzy_pinyin_enabled;
    next_state.fuzzy_pinyin_rules := engine_config.fuzzy_pinyin_rules;
    next_state.full_width_mode := engine_config.full_width_mode;
    next_state.punctuation_full_width :=
        engine_config.punctuation_full_width;
    next_state.decimal_period_after_digit := engine_config.decimal_period_after_digit;
    next_state.punctuation_ascii_symbols := engine_config.punctuation_ascii_symbols;
    next_state.auto_english := engine_config.auto_english;
    next_state.custom_phrases := Copy(engine_config.custom_phrases);
    next_state.candidate_page_size := engine_config.candidate_page_size;
    next_state.candidate_expand_on_paging := engine_config.candidate_expand_on_paging;
    next_state.candidate_page_key_scheme :=
        engine_config.candidate_page_key_scheme;
    next_state.one_key_completion_key :=
        engine_config.one_key_completion_key;
    next_state.debug_mode := engine_config.debug_mode;
    next_state.shortcuts := engine_config.shortcuts;
    if PersistentStateChanged(FState, next_state) then
        SavePersistentState(next_state);
    if FState.input_mode <> next_state.input_mode then FContexts.ClearPredictions;
    FState := next_state;
    FConfig := engine_config;
end;

procedure TncEngineService.InvalidateWork(const context: TncEngineContext);
begin
    if context = nil then Exit;
    if (FLocalCompletionHost <> nil) and (context.TabSequence <> 0) then
        FLocalCompletionHost.Invalidate(context.InstanceId);
    if (FOneKeyRerankHost <> nil) and (context.OneKeySequence <> 0) then
        FOneKeyRerankHost.Invalidate(context.InstanceId);
    context.TabSequence := 0;
    context.OneKeySequence := 0;
    context.LongCompletionPending := False;
    context.OneKeyRerankPending := False;
end;

function TncEngineService.PrepareContext(const context_id: QWord;
    const generation_id: QWord; out context: TncEngineContext): Cardinal;
begin
    context := FContexts.Find(context_id);
    if context = nil then
        Exit(c_engine_error_unknown_context);
    if generation_id > context.Generation then InvalidateWork(context);
    if not context.AdvanceGeneration(generation_id) then
        Exit(c_engine_error_stale_generation);
    Result := 0;
end;

procedure TncEngineService.SetEngineLeftContext(
    const context: TncEngineContext);
var
    left_context: string;
begin
    if (FEngine = nil) or (context = nil) then
        Exit;
    left_context := Copy(context.SurroundingText, 1,
        context.CursorOffset);
    FEngine.set_external_left_context(left_context,
        IntToHex(context.Id, 16), left_context);
end;

function TncEngineService.KeyEventToVirtualKey(
    const key_event: TncKeyEvent; out key_code: Word;
    out key_state: TncKeyState): Boolean;
var
    value: WideChar;
begin
    key_code := 0;
    key_state.shift_down := km_shift in key_event.modifiers;
    key_state.ctrl_down := km_control in key_event.modifiers;
    key_state.alt_down := km_alt in key_event.modifiers;
    key_state.caps_lock := km_caps_lock in key_event.modifiers;

    if (key_event.special_key >= sk_f1) and
        (key_event.special_key <= sk_f24) then
    begin
        key_code := VK_F1 + Ord(key_event.special_key) - Ord(sk_f1);
        Exit(True);
    end;

    case key_event.special_key of
        sk_backspace: key_code := VK_BACK;
        sk_delete: key_code := VK_DELETE;
        sk_enter: key_code := VK_RETURN;
        sk_escape: key_code := VK_ESCAPE;
        sk_space: key_code := VK_SPACE;
        sk_tab: key_code := VK_TAB;
        sk_left: key_code := VK_LEFT;
        sk_right: key_code := VK_RIGHT;
        sk_up: key_code := VK_UP;
        sk_down: key_code := VK_DOWN;
        sk_home: key_code := VK_HOME;
        sk_end: key_code := VK_END;
        sk_page_up: key_code := VK_PRIOR;
        sk_page_down: key_code := VK_NEXT;
        sk_numpad_multiply: key_code := VK_MULTIPLY;
        sk_numpad_add: key_code := VK_ADD;
        sk_numpad_subtract: key_code := VK_SUBTRACT;
        sk_numpad_decimal: key_code := VK_DECIMAL;
        sk_numpad_divide: key_code := VK_DIVIDE;
        sk_shift: key_code := VK_SHIFT;
        sk_control: key_code := VK_CONTROL;
        sk_alt: key_code := VK_MENU;
        sk_super: key_code := VK_LWIN;
        sk_caps_lock: key_code := VK_CAPITAL;
    end;
    if key_code <> 0 then
        Exit(True);

    if key_event.special_key <> sk_none then
        Exit(False);
    if key_event.text = '' then
    begin
        if km_shift in key_event.modifiers then
            key_code := VK_SHIFT
        else if km_control in key_event.modifiers then
            key_code := VK_CONTROL
        else if km_alt in key_event.modifiers then
            key_code := VK_MENU;
        Exit(key_code <> 0);
    end;
    if Length(key_event.text) <> 1 then
        Exit(False);

    value := key_event.text[1];
    if ((value >= 'a') and (value <= 'z')) then
        key_code := Ord(value) - Ord('a') + Ord('A')
    else if ((value >= 'A') and (value <= 'Z')) or
        ((value >= '0') and (value <= '9')) then
        key_code := Ord(value)
    else
        case value of
            ';', ':': key_code := VK_OEM_1;
            '=', '+': key_code := VK_OEM_PLUS;
            ',', '<': key_code := VK_OEM_COMMA;
            '-', '_': key_code := VK_OEM_MINUS;
            '.', '>': key_code := VK_OEM_PERIOD;
            '/', '?': key_code := VK_OEM_2;
            '`', '~': key_code := VK_OEM_3;
            '[', '{': key_code := VK_OEM_4;
            '\', '|': key_code := VK_OEM_5;
            ']', '}': key_code := VK_OEM_6;
            '''', '"': key_code := VK_OEM_7;
        end;
    Result := key_code <> 0;
end;

function TncEngineService.ActivateContext(
    const context: TncEngineContext): Boolean;
var
    key_event: TncKeyEvent;
    key_state: TncKeyState;
    key_code: Word;
    index: Integer;
begin
    Result := (context <> nil) and (FEngine <> nil);
    if not Result then
        Exit;
    if FLoadedContextId = context.Id then
        Exit(True);

    FEngine.end_document;

    FEngine.Reset;
    SetEngineLeftContext(context);
    key_event := Default(TncKeyEvent);
    for index := 1 to Length(context.Composition) do
    begin
        key_event.text := context.Composition[index];
        key_event.modifiers := [];
        if CharInSet(context.Composition[index], ['A'..'Z']) then
            key_event.modifiers := [km_shift];
        if (index = 1) and CharInSet(context.Composition[index], ['U','I','V']) and
            not context.QuickInputExplicitEntry then
            key_event.modifiers := [km_caps_lock];
        if (not KeyEventToVirtualKey(key_event, key_code, key_state)) or
            (not FEngine.should_handle_key(key_code, key_state)) or
            (not FEngine.process_key(key_code, key_state)) then
        begin
            FEngine.end_document;
            FEngine.Reset;
            context.ClearComposition;
            Break;
        end;
    end;
    FLoadedContextId := context.Id;
    SyncContext(context);
end;


procedure TncEngineService.NormalizeCandidates(var candidates: TncCandidateList;
    const query: string);
var
    reading: string;
    index: Integer;
begin
    for index := 0 to High(candidates) do
    begin
        // Older candidate construction paths do not initialize metadata that
        // was appended to TncCandidate later. Keep valid metadata intact and
        // normalize only out-of-range values at the service boundary.
        if Ord(candidates[index].source) > Ord(High(TncCandidateSource)) then
            candidates[index].source := cs_rule;
        if Ord(candidates[index].display_kind) >
            Ord(High(TncCandidateDisplayKind)) then
            candidates[index].display_kind := cdk_default;
        candidates[index].deletable := False;
        if candidates[index].source = cs_user then
        begin
            // A word reached by its abbreviation is stored under its own reading.
            reading := FEngine.get_personal_word_reading(candidates[index]);
            if reading = '' then
                reading := query;
            candidates[index].deletable :=
                FEngine.is_user_or_literal_entry(reading,
                candidates[index].text);
        end;
    end;
end;

procedure TncEngineService.SyncContext(const context: TncEngineContext);
var
    candidates: TncCandidateList;
    completion: TncOneKeyCompletion;
begin
    if (context = nil) or (FEngine = nil) then Exit;
    candidates := FEngine.get_candidates;
    NormalizeCandidates(candidates, FEngine.get_last_lookup_key);
    context.UpdateViewport(FConfig.candidate_expand_on_paging,
        context.Composition <> FEngine.get_composition_text,
        FEngine.get_page_index, FEngine.get_page_count,
        FEngine.candidate_paging_expanded);
    FEngine.set_candidate_paging_expanded(context.Viewport.expanded);
    context.SetComposition(FEngine.get_composition_text);
    context.SetCandidates(candidates);
    context.SetRawInput(FEngine.raw_input_candidate, FEngine.raw_input_selected);
    context.SelectCandidate(FEngine.get_selected_index);
    completion := FEngine.get_one_key_completion;
    context.SetCompletion(completion.full_pinyin, completion.text, completion.source);
    {$IFDEF CASSOTIS_BENCH_READINGS}
    nc_lm_write_line(UTF8Encode(Format('fixture_tab' + #9 + '%u' + #9 + '%u' + #9 + '%d' + #9 + '%s' + #9 + '%s',
        [context.Id, context.Generation, Ord(completion.source), completion.text, completion.full_pinyin])));
    {$ENDIF}
    context.LearnedCandidatesInvalid := False;
end;

procedure TncEngineService.PopulateResult(const context: TncEngineContext;
    var engine_result: TncEngineResult);
var
    spans: TncPinyinDiagnosticSpans;
    raw: string;
    pages: TncCandidatePages;
    index, offset: Integer;
begin
    if (context = nil) or (FEngine = nil) then
        Exit;
    SyncContext(context);
    engine_result.preedit_text := FEngine.get_preedit_text;
    engine_result.preedit_warnings := nil;
    if FEngine.config.input_mode = im_chinese then
    begin
        raw := FEngine.get_composition_text;
        spans := FInputDiagnostics.check(raw, FEngine.config.pinyin_input_scheme,
            FEngine.quick_input_active or (FEngine.raw_input_candidate <> ''));
        offset := Length(engine_result.preedit_text) - Length(raw);
        if offset >= 0 then
        begin
            SetLength(engine_result.preedit_warnings, Length(spans));
            for index := 0 to High(spans) do
            begin
                engine_result.preedit_warnings[index].start_index := offset + spans[index].start_index;
                engine_result.preedit_warnings[index].length := spans[index].length;
                engine_result.preedit_warnings[index].kind := Ord(spans[index].kind);
            end;
        end;
    end;
    engine_result.query_text := FEngine.get_last_lookup_key;
    engine_result.selection_keys := FEngine.candidate_selection_keys;
    engine_result.raw_input_candidate := FEngine.raw_input_candidate;
    engine_result.raw_input_selected := FEngine.raw_input_selected;
    engine_result.candidates := Copy(context.Candidates, 0,
        Length(context.Candidates));
    engine_result.selected_index := context.SelectedIndex;
    engine_result.page_index := FEngine.get_page_index;
    engine_result.page_count := FEngine.get_page_count;
    SetLength(pages, context.Viewport.row_count);
    for index := 0 to High(pages) do
    begin
        pages[index].page_index := context.Viewport.first_page + index;
        if pages[index].page_index = engine_result.page_index then
            pages[index].candidates := Copy(engine_result.candidates)
        else
        begin
            pages[index].candidates := FEngine.get_candidate_page_snapshot(
                pages[index].page_index);
            NormalizeCandidates(pages[index].candidates, engine_result.query_text);
        end;
    end;
    context.PublishCandidatePages(pages);
    engine_result.candidate_pages := pages;
    engine_result.candidate_revision := context.CandidateRevision;
    engine_result.completion_text := context.CompletionText;
    engine_result.completion_source := context.CompletionSource;
    // Snapshot the context on the engine thread with these candidates. Input
    // text is sent for the opt-in debug display only, never to runtime logs.
    engine_result.debug_context_enabled := FEngine.config.debug_mode;
    if engine_result.debug_context_enabled then
        engine_result.debug_context_text := FEngine.get_ranking_left_context(
            engine_result.debug_context_source, engine_result.debug_context_reported);
    if engine_result.debug_context_enabled then
        engine_result.debug_context_reported := context.SurroundingReported
    else
    begin
        engine_result.debug_context_text := '';
        engine_result.debug_context_source := lcs_none;
        engine_result.debug_context_reported := False;
    end;
end;

function TncEngineService.QueueLongNeuralCompletion(
    const context: TncEngineContext): Boolean;
var
    task: TncLocalCompletionTask;
begin
    Result := False;
    if (context <> nil) and (context.TabSequence <> 0) and (FLocalCompletionHost <> nil) then begin
        FLocalCompletionHost.Invalidate(context.InstanceId);
        context.TabSequence := 0;
    end;
    if (context = nil) or (FEngine = nil) or
        (FLocalCompletionHost = nil) or (not context.Active) or
        (context.Composition = '') then
        Exit;
    task := Default(TncLocalCompletionTask);
    task.dictionary_variant := FConfig.dictionary_variant;
    if not FEngine.get_long_neural_completion_request(task.request) then
        Exit;
    task.context_id := context.Id;
    task.context_instance_id := context.InstanceId;
    task.generation_id := context.Generation;
    if nc_lm_tracing then
    begin
        task.trace := nc_lm_trace_id(FTraceService, context.Id, context.InstanceId, context.Generation, context.TraceKey, lm_tab);
        nc_lm_event(task.trace, 'queue');
    end;
    if nc_lm_tracing then context.TabSequence := task.trace.task_seq
    else context.TabSequence := nc_lm_next_id;
    task.job := nc_lm_job(context.InstanceId, context.TabSequence, task.trace);
    Result := FLocalCompletionHost.Enqueue(task);
    if not Result then context.TabSequence := 0;
end;

function TncEngineService.QueueOneKeyRerank(const context: TncEngineContext): Boolean;
var task: TncOneKeyRerankTask;
begin
    Result := False;
    if (context <> nil) and (context.OneKeySequence <> 0) and (FOneKeyRerankHost <> nil) then begin
        FOneKeyRerankHost.Invalidate(context.InstanceId);
        context.OneKeySequence := 0;
    end;
    if (context = nil) or (FEngine = nil) or (FOneKeyRerankHost = nil) or
        not context.Active or (context.Composition = '') then Exit;
    task := Default(TncOneKeyRerankTask);
    task.dictionary_variant := FConfig.dictionary_variant;
    if not FEngine.get_one_key_rerank_request(task.request) then Exit;
    task.context_id := context.Id;
    task.context_instance_id := context.InstanceId;
    task.generation_id := context.Generation;
    if nc_lm_tracing then
    begin
        task.trace := nc_lm_trace_id(FTraceService, context.Id, context.InstanceId, context.Generation, context.TraceKey, lm_one_key);
        nc_lm_event(task.trace, 'queue');
    end;
    if nc_lm_tracing then context.OneKeySequence := task.trace.task_seq
    else context.OneKeySequence := nc_lm_next_id;
    task.job := nc_lm_job(context.InstanceId, context.OneKeySequence, task.trace);
    Result := FOneKeyRerankHost.Enqueue(task);
    if not Result then context.OneKeySequence := 0;
end;

function TncEngineService.RemoveCandidate(const context: TncEngineContext;
    const candidate_index: Integer): Boolean;
var
    candidate: TncCandidate;
    preserve_candidate: TncCandidate;
    preserve_index: Integer;
    has_preserve_candidate: Boolean;
    query: string;
begin
    Result := False;
    if (context = nil) or (FEngine = nil) or
        (candidate_index < 0) or
        (candidate_index >= Length(context.Candidates)) then
        Exit;
    candidate := context.Candidates[candidate_index];
    if not candidate.deletable then
        Exit;

    preserve_candidate := Default(TncCandidate);
    preserve_index := context.SelectedIndex;
    if (preserve_index < 0) or
        (preserve_index >= Length(context.Candidates)) then
        preserve_index := 0;
    has_preserve_candidate :=
        (preserve_index >= 0) and
        (preserve_index < Length(context.Candidates)) and
        (preserve_index <> candidate_index) and
        (Trim(context.Candidates[preserve_index].text) <> '') and
        (Trim(context.Candidates[preserve_index].text) <>
        Trim(candidate.text));
    if has_preserve_candidate then
        preserve_candidate := context.Candidates[preserve_index];

    query := FEngine.get_last_lookup_key;
    if query = '' then
        query := context.Composition;
    Result := FEngine.remove_user_candidate(query, candidate.text,
        preserve_candidate, has_preserve_candidate);
    if Result then
        SyncContext(context);
end;

function TncEngineService.CreateContext(const context_id: QWord): Boolean;
begin
    Result := FContexts.Add(context_id);
end;

function TncEngineService.DestroyContext(const context_id: QWord): Boolean;
begin
    if FLoadedContextId = context_id then
    begin
        FEngine.end_document;
        FEngine.Reset;
        FLoadedContextId := c_invalid_context_id;
    end;
    InvalidateWork(FContexts.Find(context_id));
    Result := FContexts.Remove(context_id);
end;

function TncEngineService.ResetContext(const context_id: QWord;
    const generation_id: QWord): Boolean;
var
    context: TncEngineContext;
begin
    Result := PrepareContext(context_id, generation_id, context) = 0;
    if not Result then
        Exit;
    InvalidateWork(context);
    context.ClearModifierShortcut;
    context.ClearComposition;
    if FLoadedContextId = context_id then
    begin
        // Framework reset ends the current composition but keeps the same
        // input context alive. Preserve document-local completion evidence;
        // deactivation and context destruction still perform a full reset.
        FEngine.Reset(True);
        SetEngineLeftContext(context);
    end;
end;

function TncEngineService.SetActive(const context_id: QWord;
    const active: Boolean; const generation_id: QWord): Boolean;
var
    context: TncEngineContext;
begin
    Result := PrepareContext(context_id, generation_id, context) = 0;
    if not Result then
        Exit;
    context.Active := active;
    if active then
        Result := ActivateContext(context)
    else
    begin
        InvalidateWork(context);
        context.ClearModifierShortcut;
        context.ClearComposition;
        if FLoadedContextId = context_id then
        begin
            FEngine.end_document;
            FEngine.Reset;
            FLoadedContextId := c_invalid_context_id;
        end;
    end;
end;

function TncEngineService.SetSurrounding(const context_id: QWord;
    const text: string; const cursor_offset: Integer;
    const generation_id: QWord; const reported: Boolean): Boolean;
var
    context: TncEngineContext;
begin
    Result := PrepareContext(context_id, generation_id, context) = 0;
    if not Result then
        Exit;
    if (context.SurroundingText <> text) or (context.CursorOffset <> cursor_offset) or
        (context.SurroundingReported <> reported) then context.Prediction.Clear;
    context.SetSurrounding(text, cursor_offset, reported);
    if FLoadedContextId = context_id then
        SetEngineLeftContext(context);
end;

procedure TncEngineService.EnablePrediction(const context_id: QWord);
var context: TncEngineContext;
begin
    context := FContexts.Find(context_id);
    if context <> nil then context.PredictionCapable := True;
end;

function TncEngineService.PredictionAction(const context_id, generation_id: QWord;
    operation: TncPredictionOperation; const action: TncPredictionAction): TncEngineResult;
var context: TncEngineContext; appended: Boolean;
begin
    nc_initialize_engine_result(Result);
    context := FContexts.Find(context_id);
    if (context = nil) or not context.Active or not context.PredictionCapable or
        not FState.prediction_enabled or (FState.input_mode <> im_chinese) or
        (context.Composition <> '') or not context.Prediction.Matches(action.token) or
        (generation_id < context.Generation) then Exit;
    case operation of
        po_cancel: context.Prediction.Cancel(action);
        po_choose:
            begin
                context.Prediction.Choose(action, Result);
                if Result.handled then begin
                    if generation_id > context.Generation then InvalidateWork(context);
                    context.AdvanceGeneration(generation_id);
                end;
            end;
        po_observe:
            begin
                appended := context.Prediction.AwaitingAppend;
                try
                    context.Prediction.Observe(action, FEngine.PredictionDictionary, Result);
                except
                    on E: Exception do
                    begin
                        context.Prediction.Clear;
                        nc_initialize_engine_result(Result);
                    end;
                end;
                if Result.handled then
                begin
                    context.SetSurrounding(action.text, Length(action.text));
                    if appended and (FLoadedContextId = context_id) then
                    begin
                        FEngine.prediction_appended;
                        SetEngineLeftContext(context);
                    end;
                end;
            end;
    end;
end;

function TncEngineService.GetState(out state: TncEngineState): Boolean;
begin
    SyncStateFromEngine;
    state := FState;
    state.custom_phrases := Copy(FState.custom_phrases);
    Result := True;
end;

function TncEngineService.SetState(const state: TncEngineState): Boolean;
var
    action: TncShortcutAction;
    phrase: TncCustomPhrase;
    clear_compositions: Boolean;
    next_config: TncEngineConfig;
    previous_config: TncEngineConfig;
    previous_state: TncEngineState;
    dictionary_changed: Boolean;
begin
    if Length(state.custom_phrases) > c_custom_phrase_max_count then Exit(False);
    for phrase in state.custom_phrases do
        if (nc_custom_phrase_key(phrase.shortcut) <> phrase.shortcut) or
            (phrase.shortcut = '') or not nc_custom_phrase_text_valid(phrase.text) then Exit(False);
    if (state.candidate_page_size < c_min_candidate_page_size) or
        (state.candidate_page_size > c_max_candidate_page_size) then
        Exit(False);
    if nc_candidate_page_key_conflicts_with_one_key_completion(
        state.candidate_page_key_scheme, state.one_key_completion_key) or
        (state.shortcuts.signature <> c_nc_shortcut_config_signature) or
        nc_shortcut_config_has_duplicates(state.shortcuts) then
        Exit(False);
    for action := Low(TncShortcutAction) to High(TncShortcutAction) do
        if not nc_shortcut_is_valid(nc_shortcut_for_action(
            state.shortcuts, action)) then
            Exit(False);
    clear_compositions :=
        (state.input_mode <> FState.input_mode) or
        (state.dictionary_variant <> FState.dictionary_variant) or
        (state.pinyin_scheme <> FState.pinyin_scheme) or
        (state.fuzzy_pinyin_enabled <> FState.fuzzy_pinyin_enabled) or
        (state.fuzzy_pinyin_rules <> FState.fuzzy_pinyin_rules);
    previous_state := FState;
    previous_config := FEngine.Config;
    dictionary_changed := state.dictionary_variant <>
        previous_state.dictionary_variant;
    next_config := FEngine.Config;
    ApplyStateToConfig(state, next_config);
    try
        FEngine.update_config(next_config);
    except
        on exception_value: Exception do
        begin
            FDictionaryError := UnicodeString(exception_value.Message);
            FEngine.update_config(previous_config);
            Exit(False);
        end;
    end;
    if dictionary_changed and not FEngine.dictionary_base_ready then
    begin
        FEngine.update_config(previous_config);
        FDictionaryError := 'requested dictionary variant is unavailable';
        Exit(False);
    end;
    if PersistentStateChanged(previous_state, state) and
        not SavePersistentState(state) then
    begin
        FEngine.update_config(previous_config);
        Exit(False);
    end;
    FConfig := FEngine.Config;
    FState := state;
    FState.custom_phrases := Copy(state.custom_phrases);
    if previous_state.prediction_enabled <> state.prediction_enabled then FContexts.ClearPredictions;
    if clear_compositions then
    begin
        if FLocalCompletionHost <> nil then FLocalCompletionHost.Clear;
        if FOneKeyRerankHost <> nil then FOneKeyRerankHost.Clear;
        FContexts.ClearCompositions;
        FLoadedContextId := c_invalid_context_id;
    end;
    Result := True;
end;

function TncEngineService.ImportUserWords(const path: string; out entries, imported: Integer): Boolean;
begin
    entries := 0; imported := 0;
    try
        Result := (FEngine <> nil) and FEngine.import_user_words(path, entries, imported);
    except
        entries := 0; imported := 0; Result := False;
    end;
    if not Result or (imported = 0) then Exit;
    FContexts.InvalidateLearnedCandidates;
    FLoadedContextId := c_invalid_context_id;
    FEngine.end_document;
    FEngine.Reset;
end;

function TncEngineService.ClearUserDictionary: Boolean;
begin
    Result := (FEngine <> nil) and FEngine.clear_user_dictionary;
    if not Result then
        Exit;
    if FLocalCompletionHost <> nil then FLocalCompletionHost.Clear;
    if FOneKeyRerankHost <> nil then FOneKeyRerankHost.Clear;
    FContexts.ClearCompositions;
    FLoadedContextId := c_invalid_context_id;
    FEngine.end_document;
    FEngine.Reset;
end;

function TncEngineService.UserDataChanged: Boolean;
var
    stored: TncEngineState;
    config: TncEngineConfig;
begin
    // Unlike an import, no reset: someone may be typing. The candidates of each
    // context are rebuilt from the merged learning at its next request.
    Result := FEngine <> nil;
    if not Result then
        Exit;
    if FStateStore <> nil then
    begin
        if not FStateStore.LoadEngineState(stored) then Exit(False);
        if not nc_custom_phrases_equal(stored.custom_phrases, FState.custom_phrases) then
        begin
            config := FEngine.Config;
            config.custom_phrases := Copy(stored.custom_phrases);
            FEngine.update_config(config);
            FConfig := FEngine.Config;
            FState.custom_phrases := Copy(stored.custom_phrases);
        end;
    end;
    FEngine.note_user_data_changed;
    FContexts.InvalidateLearnedCandidates;
    FLoadedContextId := c_invalid_context_id;
end;

procedure TncEngineService.SuspendCharLm(const value: Boolean);
begin
    if FCharLmHost <> nil then
        FCharLmHost.set_suspended(value);
    if FLmRepairHost <> nil then
        FLmRepairHost.set_suspended(value);
end;

function TncEngineService.RegisterPoll: QWord;
begin
    Result := nc_lm_next_id;
    EnterCriticalSection(FPollLock);
    try
        FPollJob := nc_lm_job(0, Result);
        FPollTrace := Default(TncLmTraceId);
        FRetryPoll := False;
    finally LeaveCriticalSection(FPollLock); end;
end;

procedure TncEngineService.EndPoll(ticket: QWord);
begin
    EnterCriticalSection(FPollLock);
    try
        if (FPollJob <> nil) and (FPollJob.Sequence = ticket) then FPollJob := nil;
    finally LeaveCriticalSection(FPollLock); end;
end;

function TncEngineService.InterruptPoll(ticket: QWord; other_context: Boolean): Boolean;
begin
    Result := False;
    EnterCriticalSection(FPollLock);
    try
        if (FPollJob = nil) or (FPollJob.Sequence <> ticket) then Exit;
        FPollJob.Cancel;
        FRetryPoll := other_context;
        Result := FCharLmPassRunning <> 0;
        if Result then begin
            if nc_lm_tracing then nc_lm_event(FPollTrace, 'invalidated');
            SuspendCharLm(True);
        end;
    finally LeaveCriticalSection(FPollLock); end;
end;

function TncEngineService.InterruptCharLmPass: Boolean;
begin
    EnterCriticalSection(FPollLock);
    try
        Result := (FPollJob <> nil) and (FCharLmPassRunning <> 0);
        if Result then begin
            FPollJob.Cancel;
            SuspendCharLm(True);
        end;
    finally LeaveCriticalSection(FPollLock); end;
end;

{ With char_lm_deferred a key runs as if the character LM had not loaded yet:
  dictionary ranking only, which is what the frontend shows at once. The key
  is marked pending, and PollResult reruns its candidates with the model. A
  newer key makes that poll stale, so a fast typist's intermediate keys never
  wait for the model.
  The key's Tab completion and one-key rerank (char_lm_async) are queued by that
  poll, after the model has ranked: queued from the dictionary's ranking they
  would be checked against the model's and thrown away, and a same-generation
  result thrown away also ends the frontend's polling for the right one. }
function TncEngineService.ProcessKey(const context_id: QWord;
    const generation_id: QWord;
    const key_event: TncKeyEvent): TncEngineResult;
var
    deferred: Boolean;
    context: TncEngineContext;
begin
    if nc_lm_tracing then
    begin
        context := FContexts.Find(context_id);
        if context <> nil then
        begin
            Inc(FTraceKey);
            context.TraceKey := FTraceKey;
            nc_lm_current := nc_lm_trace_id(FTraceService, context_id, context.InstanceId, generation_id, FTraceKey, lm_edit);
            nc_lm_event(nc_lm_current, 'start');
        end;
    end;
    deferred := g_char_lm_deferred and (FCharLmHost <> nil) and (FLmRepairHost <> nil) and
        (FCharLmHost.model_state = 1);
    if not deferred then
        Exit(ProcessKeyCore(context_id, generation_id, key_event));
    SuspendCharLm(True);
    FDeferringKey := True;
    try
        Result := ProcessKeyCore(context_id, generation_id, key_event);
    finally
        FDeferringKey := False;
        SuspendCharLm(False);
    end;
    if (Result.error_code <> 0) or not Result.handled then
        Exit;
    context := FContexts.Find(context_id);
    if (context <> nil) and (context.Generation = generation_id) and
        (context.Composition <> '') then
    begin
        context.CharLmRerankPending := True;
        Result.async_pending := True;
    end;
end;

function TncEngineService.ProcessKeyCore(const context_id: QWord;
    const generation_id: QWord;
    const key_event: TncKeyEvent): TncEngineResult;
var
    context: TncEngineContext;
    key_code: Word;
    key_state: TncKeyState;
    shortcut_action: TncShortcutAction;
    shortcut_value: TncShortcut;
    shortcut_matched: Boolean;
    normalized_key_code: Word;
    execute_modifier_shortcut: Boolean;
    modifier_release: Boolean;
    next_state: TncEngineState;
    raw_key_state: TncKeyState;
    raw_commit_text: string;
    engine_commit_text: string;
begin
    nc_initialize_engine_result(Result);
    Result.error_code := PrepareContext(context_id, generation_id, context);
    case Result.error_code of
        c_engine_error_unknown_context:
            Result.error_text := 'Unknown input context';
        c_engine_error_stale_generation:
            Result.error_text := 'Stale input generation';
    end;
    if Result.error_code <> 0 then
        Exit;
    if not key_event.is_release then context.Prediction.Clear;
    FEngine.CollectPrediction := context.PredictionCapable and FState.prediction_enabled;
    if not KeyEventToVirtualKey(key_event, key_code, key_state) then
    begin
        if not key_event.is_release then
            context.CancelModifierShortcut;
        Exit;
    end;

    normalized_key_code := nc_normalize_shortcut_key_code(key_code);
    modifier_release := False;
    shortcut_matched := False;
    if key_event.is_release then
    begin
        if not context.FinishModifierShortcut(normalized_key_code,
            shortcut_action, execute_modifier_shortcut) then
            Exit;
        if not execute_modifier_shortcut then
            Exit;
        modifier_release := True;
        shortcut_matched := True;
    end
    else
    begin
        if context.ModifierShortcutPending and
            (normalized_key_code <> context.ModifierShortcutKeyCode) then
            context.CancelModifierShortcut;
        if km_super in key_event.modifiers then
            Exit;
        shortcut_matched := nc_find_shortcut_action(FEngine.Config.shortcuts,
            key_code, key_state, shortcut_action);
        if shortcut_matched then
        begin
            shortcut_value := nc_shortcut_for_action(FEngine.Config.shortcuts,
                shortcut_action);
            if nc_shortcut_is_modifier_only(shortcut_value) then
            begin
                if key_event.is_repeat then
                    Exit;
                if not context.ModifierShortcutPending then
                    context.BeginModifierShortcut(shortcut_action,
                        normalized_key_code);
                Exit;
            end;
        end;
    end;

    if shortcut_matched then
    begin
        if key_event.is_repeat then
            Exit;
        if shortcut_action = sa_dictionary_variant_toggle then
        begin
            next_state := FState;
            if next_state.dictionary_variant = dv_traditional then
                next_state.dictionary_variant := dv_simplified
            else
                next_state.dictionary_variant := dv_traditional;
            Result.handled := SetState(next_state);
            if not Result.handled then
            begin
                Result.error_code := c_engine_error_dictionary_unavailable;
                Result.error_text := FDictionaryError;
            end;
            Exit;
        end;
    end;

    if not DictionaryReady then
    begin
        Result.error_code := c_engine_error_dictionary_unavailable;
        Result.error_text := 'Input dictionary is unavailable';
        Exit;
    end;
    if not ActivateContext(context) then
    begin
        Result.error_code := c_engine_error_dictionary_unavailable;
        Result.error_text := 'Input engine is unavailable';
        Exit;
    end;

    if (key_event.special_key = sk_delete) and key_state.ctrl_down and
        (not key_state.alt_down) then
    begin
        if (context.SelectedIndex >= 0) and
            (context.SelectedIndex < Length(context.Candidates)) and
            context.Candidates[context.SelectedIndex].deletable then
        begin
            Result.handled := RemoveCandidate(context, context.SelectedIndex);
            PopulateResult(context, Result);
        end;
        Exit;
    end;

    try
        FEngine.set_punctuation_preceding_char(Char(key_event.punctuation_preceding_char));
        raw_commit_text := '';
        // Caps Lock reports a lock-state transition, not a modifier release.
        // Both standalone mode keys preserve the original composition before
        // the engine's mode change resets it (including double-pinyin codes).
        if shortcut_matched and (modifier_release or (key_code = VK_CAPITAL)) and
            (shortcut_action = sa_input_mode_toggle) and
            (FState.input_mode = im_chinese) and
            (context.Composition <> '') then
        begin
            raw_key_state := Default(TncKeyState);
            if FEngine.should_handle_key(VK_RETURN, raw_key_state) and
                FEngine.process_key(VK_RETURN, raw_key_state) then
                FEngine.commit_text(raw_commit_text);
        end;

        if not FEngine.should_handle_key(key_code, key_state) then
        begin
            if raw_commit_text <> '' then
            begin
                Result.handled := True;
                Result.commit_text := raw_commit_text;
                SyncStateFromEngine;
                PopulateResult(context, Result);
            end;
            Exit;
        end;

        if context.Composition = '' then
            context.QuickInputExplicitEntry := key_state.shift_down and
                not key_state.caps_lock and
                ((key_code = Ord('U')) or (key_code = Ord('I')) or (key_code = Ord('V')));
        Result.handled := FEngine.process_key(key_code, key_state);
        if Result.handled then
        begin
            engine_commit_text := '';
            FEngine.commit_text(engine_commit_text);
            if raw_commit_text <> '' then
                Result.commit_text := raw_commit_text
            else
                Result.commit_text := engine_commit_text;
        end;
        SyncStateFromEngine;
        PopulateResult(context, Result);
        if FEngine.CollectPrediction and (Result.commit_text <> '') and
            (Result.preedit_text = '') and (FEngine.PredictionPath <> '') and
            not shortcut_matched and (FState.input_mode = im_chinese) then
            context.Prediction.BeginCommit(Result.commit_text, FEngine.PredictionPath, Result);
        if FDeferringKey then
        begin
            // Queued by the poll that ranks this key with the model (ProcessKey).
            context.LongCompletionPending := False;
            context.OneKeyRerankPending := False;
        end
        else
        begin
            context.LongCompletionPending := QueueLongNeuralCompletion(context);
            context.OneKeyRerankPending := QueueOneKeyRerank(context);
        end;
        Result.async_pending := context.LongCompletionPending or context.OneKeyRerankPending;
    except
        on exception_value: Exception do
        begin
            Result.handled := False;
            Result.error_code := c_engine_error_dictionary_query;
            Result.error_text := UnicodeString(exception_value.Message);
            FDictionaryError := UnicodeString(exception_value.Message);
        end;
    end;
end;

function TncEngineService.PollResult(const context_id: QWord;
    const generation_id: QWord): TncEngineResult;
var
    context: TncEngineContext;
    finished: TncLocalCompletionFinished;
    one_key: TncOneKeyRerankFinished;
    delivered, temporary_ticket, retry: Boolean;
    job: IncLmJob;
    previous_flag: PLongInt;
    outcome: TncLmOutcome;
    queue_completion: Boolean;
    previous: TncRerankedViewport;
begin
    nc_initialize_engine_result(Result);
    context := FContexts.Find(context_id);
    if (context = nil) or (context.Generation <> generation_id) or
        not context.Active then Exit;
    if nc_lm_tracing then
    begin
        nc_lm_current := nc_lm_trace_id(FTraceService, context_id, context.InstanceId, generation_id, context.TraceKey, lm_poll);
        nc_lm_event(nc_lm_current, 'poll', Ord(context.CharLmRerankPending) + 2*Ord(context.LongCompletionPending) + 4*Ord(context.OneKeyRerankPending));
    end;
    previous := Default(TncRerankedViewport);
    if (FLoadedContextId = context.Id) and (Length(context.CandidatePages) > 0) then
    begin
        previous.generation := generation_id;
        previous.revision := context.CandidateRevision;
        previous.query := FEngine.get_last_lookup_key;
        previous.preedit := FEngine.get_preedit_text;
        previous.pages := context.CandidatePages;
        previous.read_pages := context.ReadPages;
    end;
    delivered := False;
    queue_completion := False;
    if context.LearnedCandidatesInvalid then
    begin
        InvalidateWork(context);
        if not ActivateContext(context) then Exit;
        delivered := True;
    end;
    if context.LongCompletionPending and (FLocalCompletionHost <> nil) and
        FLocalCompletionHost.TryPopFinishedFor(context.InstanceId, context.TabSequence, finished, outcome) then
    begin
        context.LongCompletionPending := False;
        context.TabSequence := 0;
        if not ActivateContext(context) then Exit;
        if (outcome = lm_success) and (finished.task.generation_id = generation_id) then
            FEngine.apply_long_neural_completion(finished.task.request, finished.completion_result);
        delivered := True;
    end;
    if context.OneKeyRerankPending and (FOneKeyRerankHost <> nil) and
        FOneKeyRerankHost.TryPopFinishedFor(context.InstanceId, context.OneKeySequence, one_key, outcome) then
    begin
        context.OneKeyRerankPending := False;
        context.OneKeySequence := 0;
        if not ActivateContext(context) then Exit;
        if (outcome = lm_success) and (one_key.task.generation_id = generation_id) then FEngine.apply_one_key_rerank(one_key.task.request, one_key.chosen);
        delivered := True;
    end;
    if context.CharLmRerankPending then
    begin
        context.CharLmRerankPending := False;
        if not ActivateContext(context) then Exit;
        EnterCriticalSection(FPollLock);
        try
            // The embedded batch client uses the original unticketed poll ABI.
            temporary_ticket := FPollJob = nil;
            if temporary_ticket then begin
                FPollJob := nc_lm_job(0, nc_lm_next_id);
                FRetryPoll := False;
            end;
            job := FPollJob;
            if nc_lm_tracing then FPollTrace := nc_lm_current;
            FCharLmPassRunning := 1;
            SuspendCharLm(False);
        finally LeaveCriticalSection(FPollLock); end;
        previous_flag := nc_lm_flag;
        if nc_lm_cancel_foreground then nc_lm_flag := job.Flag;
        try
            try
                if (InterlockedCompareExchange(job.Flag^,0,0) = 0) and FEngine.rebuild_candidates_for_char_lm then
                    delivered := True;
            except
                // As ProcessKey reports a failed lookup.
                on exception_value: Exception do
                begin
                    Result.error_code := c_engine_error_dictionary_query;
                    Result.error_text := UnicodeString(exception_value.Message);
                    Exit;
                end;
            end;
        finally
            nc_lm_flag := previous_flag;
            EnterCriticalSection(FPollLock);
            try
                FCharLmPassRunning := 0;
                queue_completion := InterlockedCompareExchange(job.Flag^,0,0) = 0;
                retry := not queue_completion and FRetryPoll;
                if temporary_ticket then FPollJob := nil;
                SuspendCharLm(False);
            finally LeaveCriticalSection(FPollLock); end;
        end;
        // The model has ranked: now the key's Tab completion and its rerank, which
        // ProcessKey held back. Not after a newer key cut the pass short, since
        // that key's own poll queues them.
        if retry then begin
            // A different peer preempted useful work. Keep this client's
            // displayed snapshot and let its next poll retry its own generation.
            context.CharLmRerankPending := True;
            Result.async_pending := True;
            Exit;
        end;
        if not queue_completion then Exit;
    end;
    if not delivered then
    begin
        // Nothing rebuilt (the user pages through the candidates): they start
        // from the page the key left.
        if queue_completion then
        begin
            context.LongCompletionPending := QueueLongNeuralCompletion(context);
            context.OneKeyRerankPending := QueueOneKeyRerank(context);
            Result.handled := True;
            PopulateResult(context, Result);
            Result.async_pending := context.LongCompletionPending or context.OneKeyRerankPending;
        end;
        Exit;
    end;
    Result.handled := True;
    PopulateResult(context, Result);
    if (previous.revision <> 0) and (previous.revision <> Result.candidate_revision) and
        (previous.query = Result.query_text) and (previous.preedit = Result.preedit_text) then
    begin
        previous.ranked_revision := Result.candidate_revision;
        context.BeforeRerank := previous;
    end;
    // After PopulateResult, as ProcessKeyCore queues them: the page it settles
    // is what the Tab completion continues, and its request follows that page.
    if queue_completion then
    begin
        context.LongCompletionPending := QueueLongNeuralCompletion(context);
        context.OneKeyRerankPending := QueueOneKeyRerank(context);
    end;
    Result.async_pending := context.LongCompletionPending or context.OneKeyRerankPending;
end;

function TncEngineService.CandidateActionVerified(const context_id, generation_id,
    revision: QWord; const page_index, candidate_index: Integer;
    const remove: Boolean; const expected_query, expected_text,
    expected_comment: string): TncEngineResult;
var
    context: TncEngineContext;
    page: TncCandidatePage;
    snapshot: TncCandidateList;
    published: Boolean;
    key_event: TncKeyEvent;
    previous: TncRerankedViewport;
    published_pages, read_pages: TncCandidatePages;
    shown: TncCandidate;
    selected_page, selected_index, p: Integer;

    function FindOnPage(const number: Integer): Boolean;
    var i: Integer; candidates: TncCandidateList;
    begin
        candidates := FEngine.get_candidate_page_snapshot(number);
        NormalizeCandidates(candidates, expected_query);
        for i := 0 to High(candidates) do
            if (candidates[i].text = shown.text) and (candidates[i].comment = shown.comment) and
                (candidates[i].source = shown.source) and (candidates[i].display_kind = shown.display_kind) then
            begin
                selected_page := number;
                selected_index := i;
                Exit(True);
            end;
        Result := False;
    end;
begin
    nc_initialize_engine_result(Result);
    Result.error_code := PrepareContext(context_id, generation_id, context);
    if Result.error_code <> 0 then Exit;
    if not context.Active then Exit;
    try
        if not ActivateContext(context) then
        begin
            Result.error_code := c_engine_error_dictionary_unavailable;
            Result.error_text := FDictionaryError;
            Exit;
        end;
        if (candidate_index = -1) and (not remove) and (page_index = 0) and
            (revision <> 0) and (revision = context.CandidateRevision) and
            (FEngine.get_last_lookup_key = expected_query) and
            (expected_text <> '') and (expected_comment = '') and
            (context.RawInputCandidate = expected_text) and
            (FEngine.raw_input_candidate = expected_text) then
        begin
            published := FEngine.get_page_index = 0;
            for page in context.CandidatePages do
                published := published or (page.page_index = 0);
            if published and FEngine.activate_raw_input_candidate then
            begin
                key_event := Default(TncKeyEvent);
                key_event.special_key := sk_space;
                Exit(ProcessKey(context_id, generation_id, key_event));
            end;
        end;
        selected_page := page_index;
        selected_index := candidate_index;
        published := False;
        previous := context.BeforeRerank;
        context.BeforeRerank := Default(TncRerankedViewport);
        if (revision <> 0) and (FEngine.get_last_lookup_key = expected_query) and
            (candidate_index >= 0) then
        begin
            if revision = context.CandidateRevision then
            begin
                published_pages := context.CandidatePages;
                if not remove then read_pages := context.ReadPages;
            end
            else if (not remove) and (generation_id > 0) and (previous.generation = generation_id - 1) and
                (previous.revision = revision) and (previous.ranked_revision = context.CandidateRevision) and
                (previous.query = expected_query) and (previous.preedit = FEngine.get_preedit_text) then
            begin
                published_pages := previous.pages;
                read_pages := previous.read_pages;
            end;
            if (page_index >= 0) and (page_index < Length(read_pages)) and
                (candidate_index < Length(read_pages[page_index].candidates)) then
            begin
                shown := read_pages[page_index].candidates[candidate_index];
                published := (shown.text = expected_text) and (shown.comment = expected_comment);
            end
            else for page in published_pages do
                if (page.page_index = page_index) and
                    (candidate_index < Length(page.candidates)) then
                begin
                    shown := page.candidates[candidate_index];
                    published := (shown.text = expected_text) and (shown.comment = expected_comment)
                        and ((not remove) or shown.deletable);
                    Break;
                end;
        end;
        if published and (revision <> context.CandidateRevision) then
        begin
            // The poll won the race with a click. Locate the exact candidate
            // again, including when its new rank puts it on another page.
            published := FindOnPage(page_index);
            if not published then
                for p := 0 to FEngine.get_page_count - 1 do
                    if (p <> page_index) and FindOnPage(p) then
                    begin
                        published := True;
                        Break;
                    end;
        end;
        if published then
            snapshot := FEngine.get_candidate_page_snapshot(selected_page);
        if published and (selected_index < Length(snapshot)) and
            (snapshot[selected_index].text = expected_text) and
            (snapshot[selected_index].comment = expected_comment) and
            FEngine.activate_candidate_page(selected_page, selected_index) then
        begin
            if remove then
            begin
                SyncContext(context);
                Result.handled := RemoveCandidate(context, selected_index);
            end
            else
            begin
                key_event := Default(TncKeyEvent);
                key_event.special_key := sk_space;
                Exit(ProcessKey(context_id, generation_id, key_event));
            end;
        end;
        PopulateResult(context, Result);
    except
        on exception_value: Exception do
        begin
            Result.error_code := c_engine_error_dictionary_query;
            Result.error_text := UnicodeString(exception_value.Message);
        end;
    end;
end;

function TncEngineService.CandidatePagesVerified(const context_id, generation_id,
    revision: QWord; const first_page, page_count: Integer): TncEngineResult;
var
    context: TncEngineContext;
    pages: TncCandidatePages;
    snapshot: TncCandidateList;
    last_page, index, count: Integer;
begin
    // A scrolling candidate list (the iOS keyboard) reads the pages after the
    // visible one. Paging keys would do it too, but they move the selection
    // and count as navigation, which ends the deferred character LM ranking.
    nc_initialize_engine_result(Result);
    Result.error_code := PrepareContext(context_id, generation_id, context);
    if Result.error_code <> 0 then Exit;
    if not context.Active then Exit;
    try
        if not ActivateContext(context) then
        begin
            Result.error_code := c_engine_error_dictionary_unavailable;
            Result.error_text := FDictionaryError;
            Exit;
        end;
        // Only pages of the list the client shows; anything newer is unhandled.
        if (revision = 0) or (revision <> context.CandidateRevision) or
            (context.Composition = '') then
            Exit;
        Result.handled := True;
        Result.page_index := FEngine.get_page_index;
        Result.page_count := FEngine.get_page_count;
        Result.candidate_revision := context.CandidateRevision;
        last_page := first_page + page_count - 1;
        if last_page >= Result.page_count then
            last_page := Result.page_count - 1;
        if last_page < first_page then
            Exit;
        // A page the engine has no copy of ends the answer: rows are contiguous.
        SetLength(pages, last_page - first_page + 1);
        count := 0;
        for index := first_page to last_page do
        begin
            snapshot := FEngine.get_candidate_page_snapshot(index);
            if Length(snapshot) = 0 then
                Break;
            NormalizeCandidates(snapshot, FEngine.get_last_lookup_key);
            pages[count].page_index := index;
            pages[count].candidates := snapshot;
            Inc(count);
        end;
        SetLength(pages, count);
        Result.candidate_pages := pages;
        context.RememberReadPages(pages);
    except
        on exception_value: Exception do
        begin
            Result.handled := False;
            Result.candidate_pages := nil;
            Result.error_code := c_engine_error_dictionary_query;
            Result.error_text := UnicodeString(exception_value.Message);
        end;
    end;
end;

function TncEngineService.RemoveCandidateVerified(const context_id,
    generation_id: QWord; const candidate_index: Integer;
    const expected_query, expected_text, expected_comment: string): TncEngineResult;
var
    context: TncEngineContext;
begin
    nc_initialize_engine_result(Result);
    Result.error_code := PrepareContext(context_id, generation_id, context);
    if Result.error_code <> 0 then
        Exit;
    try
        if not ActivateContext(context) then
        begin
            Result.error_code := c_engine_error_dictionary_unavailable;
            Result.error_text := FDictionaryError;
            Exit;
        end;
        // A menu can outlive an asynchronous refresh or a configuration change.
        // Verify identity against the current list before mutating user data.
        SyncContext(context);
        if (FEngine.get_last_lookup_key = expected_query) and
            (candidate_index >= 0) and
            (candidate_index < Length(context.Candidates)) and
            (context.Candidates[candidate_index].text = expected_text) and
            (context.Candidates[candidate_index].comment = expected_comment) then
            Result.handled := RemoveCandidate(context, candidate_index);
        PopulateResult(context, Result);
    except
        on exception_value: Exception do
        begin
            Result.error_code := c_engine_error_dictionary_query;
            Result.error_text := UnicodeString(exception_value.Message);
        end;
    end;
end;

function TncEngineService.ContextCount: Integer;
begin
    Result := FContexts.Count;
end;

procedure TncEngineService.ClearContexts;
begin
    if FLocalCompletionHost <> nil then FLocalCompletionHost.Clear;
    if FOneKeyRerankHost <> nil then FOneKeyRerankHost.Clear;
    FContexts.Clear;
    FEngine.end_document;
    FEngine.Reset;
    FLoadedContextId := c_invalid_context_id;
end;

function TncEngineService.DictionaryReady: Boolean;
begin
    Result := (FEngine <> nil) and FEngine.dictionary_base_ready;
end;

function TncEngineService.UserDictionaryReady: Boolean;
begin
    Result := (FEngine <> nil) and FEngine.dictionary_user_ready;
end;

function TncEngineService.RemoveUserCandidate(const context_id: QWord;
    const generation_id: QWord; const candidate_index: Integer): Boolean;
var
    context: TncEngineContext;
begin
    Result := PrepareContext(context_id, generation_id, context) = 0;
    if not Result then
        Exit;
    Result := ActivateContext(context) and
        RemoveCandidate(context, candidate_index);
end;

end.
