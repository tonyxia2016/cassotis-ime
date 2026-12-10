unit nc_core_bridge;

{ The C ABI of cassotis_core.h. This is the only unit an embedding host sees:
  it stands where nc_unix_socket_server stands in the macOS engine. No Pascal
  exception may cross it. The host passes the one context id it created through
  unchanged, so no external/internal mapping is needed here. }

{$codepage utf8}
{$mode delphiunicode}
{$H+}

interface

function cassotis_core_open(dictionary_path, user_dictionary_path,
    resource_dir, data_dir: PAnsiChar): LongInt; cdecl;
function cassotis_core_dispatch(request: PByte; request_length: Cardinal;
    response: PByte; response_capacity: Cardinal): LongInt; cdecl;
function cassotis_core_last_error(buffer: PAnsiChar; capacity: Cardinal): Cardinal; cdecl;
procedure cassotis_core_trim(level: LongInt); cdecl;
procedure cassotis_core_close; cdecl;
function cassotis_core_set_option(name: PAnsiChar; value: LongInt): LongInt; cdecl;
function cassotis_core_cache_census(buffer: PAnsiChar; capacity: Cardinal): Cardinal; cdecl;
function cassotis_core_model_state(timeout_ms: LongInt): LongInt; cdecl;
function cassotis_core_parse_phrases(json: PAnsiChar; json_length: Cardinal;
    output: PByte; capacity: Cardinal): LongInt; cdecl;
function cassotis_core_begin_poll: QWord; cdecl;
procedure cassotis_core_end_poll(ticket: QWord); cdecl;
function cassotis_core_interrupt_poll(ticket: QWord): LongInt; cdecl;
procedure cassotis_core_interrupt; cdecl;
function cassotis_core_try_interrupt: LongInt; cdecl;

implementation

uses
    SysUtils,
    nc_types, nc_lm_work,
    nc_custom_phrases,
    nc_cache_policy,
    nc_runtime_paths,
    nc_engine_service,
    nc_ipc_protocol,
    nc_ipc_dispatcher;

const
    c_ok = 0;
    c_err_state = -1;
    c_err_arg = -2;
    c_err_open = -3;
    c_err_frame = -4;
    c_err_exception = -5;

var
    g_service: TncEngineService = nil;
    g_interrupt_target: TncEngineService = nil;
    g_interrupt_lock: TRTLCriticalSection;
    g_dispatcher: TncIpcDispatcher = nil;
    // Only an undersized read keeps a frame. A retry copies the original answer.
    g_pending_request, g_pending_reply: TBytes;
    g_last_error: UTF8String = '';

procedure set_error(const text: string);
begin
    g_last_error := UTF8Encode(text);
end;

function from_c(const value: PAnsiChar): string;
begin
    if value = nil then
        Exit('');
    Result := UTF8Decode(UTF8String(value));
end;

function cassotis_core_open(dictionary_path, user_dictionary_path,
    resource_dir, data_dir: PAnsiChar): LongInt; cdecl;
var
    dictionary: string;
begin
    try
        if g_service <> nil then
        begin
            set_error('engine is already open');
            Exit(c_err_state);
        end;
        dictionary := from_c(dictionary_path);
        if dictionary = '' then
        begin
            set_error('dictionary path is required');
            Exit(c_err_arg);
        end;
        nc_set_host_paths(from_c(resource_dir), from_c(data_dir));
        g_service := TncEngineService.Create(dictionary, '',
            from_c(user_dictionary_path));
        if not g_service.DictionaryReady then
        begin
            set_error('dictionary open failed: ' + g_service.DictionaryError);
            FreeAndNil(g_service);
            Exit(c_err_open);
        end;
        g_dispatcher := TncIpcDispatcher.Create(g_service);
        EnterCriticalSection(g_interrupt_lock);
        g_interrupt_target := g_service;
        LeaveCriticalSection(g_interrupt_lock);
        Result := c_ok;
    except
        on E: Exception do
        begin
            set_error(E.ClassName + ': ' + E.Message);
            FreeAndNil(g_dispatcher);
            FreeAndNil(g_service);
            Result := c_err_exception;
        end;
    end;
end;

function cassotis_core_dispatch(request: PByte; request_length: Cardinal;
    response: PByte; response_capacity: Cardinal): LongInt; cdecl;
var
    frame, reply: TBytes;
    envelope, answer: TncIpcEnvelope;
    consumed: SizeInt;
    decode_error: string;
begin
    try
        if g_dispatcher = nil then
            Exit(c_err_state);
        if (request = nil) or (request_length = 0) or
            (request_length > c_ipc_header_size + c_ipc_max_payload_size) then
            Exit(c_err_arg);
        SetLength(frame, request_length);
        Move(request^, frame[0], request_length);
        if not nc_try_decode_ipc_frame(frame, envelope, consumed, decode_error) then
        begin
            set_error(decode_error);
            Exit(c_err_frame);
        end;
        if (Length(g_pending_request) = Length(frame)) and
            CompareMem(@frame[0], Pointer(g_pending_request), Length(frame)) then
            reply := g_pending_reply
        else
        begin
            g_pending_request := nil;
            g_pending_reply := nil;
            g_dispatcher.DispatchRequest(envelope, answer);
            reply := nc_encode_ipc_frame(answer);
        end;
        Result := Length(reply);
        if (response <> nil) and (Cardinal(Result) <= response_capacity) then
        begin
            Move(reply[0], response^, Result);
            g_pending_request := nil;
            g_pending_reply := nil;
        end
        else
        begin
            g_pending_request := frame;
            g_pending_reply := reply;
        end;
    except
        on E: Exception do
        begin
            set_error(E.ClassName + ': ' + E.Message);
            Result := c_err_exception;
        end;
    end;
end;

function cassotis_core_last_error(buffer: PAnsiChar; capacity: Cardinal): Cardinal; cdecl;
var
    count: Cardinal;
begin
    Result := Length(g_last_error);
    if (buffer = nil) or (capacity = 0) then
        Exit;
    count := Result;
    if count >= capacity then
        count := capacity - 1;
    if count > 0 then
        Move(g_last_error[1], buffer^, count);
    buffer[count] := #0;
end;

procedure cassotis_core_trim(level: LongInt); cdecl;
begin
    try
        if g_service <> nil then
            g_service.TrimMemory(level);
    except
        on E: Exception do
            set_error(E.ClassName + ': ' + E.Message);
    end;
end;

function cassotis_core_set_option(name: PAnsiChar; value: LongInt): LongInt; cdecl;
var
    key: AnsiString;
begin
    Result := c_ok;
    key := AnsiString(name);
    if key = 'cache_percent' then
        g_cache_percent := value
    else if key = 'sqlite_cache_kib' then
        g_sqlite_cache_kib := value
    else if key = 'sqlite_mmap_mib' then
        g_sqlite_mmap_mib := value
    else if key = 'query_path_on_demand' then
        g_query_path_on_demand := value <> 0
    else if key = 'lm_cancel_background' then
        nc_lm_cancel_background := value <> 0
    else if key = 'lm_cancel_foreground' then
        nc_lm_cancel_foreground := value <> 0
    else if key = 'tab_early_stop' then
        g_tab_early_stop := value <> 0
    else if key = 'deterministic_search' then
        g_deterministic_search := value <> 0
    else if key = 'compact_queues' then
        g_compact_queues := value <> 0
    else if key = 'prewarm_short_lookups' then
        g_prewarm_short_lookups := value <> 0
    else if key = 'char_lm' then
        g_char_lm_enabled := value <> 0
    else if key = 'char_lm_async' then
        g_char_lm_async := value <> 0
    else if key = 'char_lm_deferred' then
        g_char_lm_deferred := value <> 0
    else
        Result := c_err_arg;
end;

var
    g_census: UTF8String = '';

procedure census_line(const name: string; const count: Integer);
begin
    g_census := g_census + UTF8Encode(name) + '=' + UTF8String(IntToStr(count)) + #10;
end;

function cassotis_core_cache_census(buffer: PAnsiChar; capacity: Cardinal): Cardinal; cdecl;
var
    count: Cardinal;
begin
    Result := 0;
    try
        g_census := '';
        if g_service <> nil then
            g_service.CacheCensus(census_line);
        Result := Length(g_census);
        if (buffer <> nil) and (capacity > 0) then
        begin
            count := Result;
            if count >= capacity then
                count := capacity - 1;
            if count > 0 then
                Move(g_census[1], buffer^, count);
            buffer[count] := #0;
        end;
    except
        on E: Exception do
            set_error(E.ClassName + ': ' + E.Message);
    end;
end;

{ The keyboard takes custom phrases from the clipboard; parsing them here means it
  accepts exactly what the macOS settings accept from a file. }
function cassotis_core_parse_phrases(json: PAnsiChar; json_length: Cardinal;
    output: PByte; capacity: Cardinal): LongInt; cdecl;
var
    source: UTF8String;
    phrases: TncCustomPhraseList;
    parts: array of UTF8String;
    data: TBytes;
    idx, offset: Integer;

    procedure put_length(const value: Cardinal);
    begin
        data[offset] := Byte(value);
        data[offset + 1] := Byte(value shr 8);
        data[offset + 2] := Byte(value shr 16);
        data[offset + 3] := Byte(value shr 24);
        Inc(offset, 4);
    end;

begin
    try
        if (json = nil) and (json_length > 0) then
        begin
            set_error('phrase text is missing');
            Exit(c_err_arg);
        end;
        SetLength(source, json_length);
        if json_length > 0 then
            Move(json^, source[1], json_length);
        if not nc_parse_custom_phrases(UTF8Decode(source), phrases) then
        begin
            set_error('not a custom phrase list');
            Exit(c_err_arg);
        end;
        { At most 1024 phrases of 32 letters and 4096 UTF-16 units (12 KB as UTF-8):
          about 13 MB at most, so Integer offsets do. }
        SetLength(parts, 2 * Length(phrases));
        offset := 4;
        for idx := 0 to High(phrases) do
        begin
            parts[2 * idx] := UTF8Encode(phrases[idx].shortcut);
            parts[2 * idx + 1] := UTF8Encode(phrases[idx].text);
        end;
        for idx := 0 to High(parts) do
            Inc(offset, 4 + Length(parts[idx]));
        SetLength(data, offset);
        offset := 0;
        put_length(Length(phrases));
        for idx := 0 to High(parts) do
        begin
            put_length(Length(parts[idx]));
            if Length(parts[idx]) > 0 then
                Move(parts[idx][1], data[offset], Length(parts[idx]));
            Inc(offset, Length(parts[idx]));
        end;
        Result := Length(data);
        if (output <> nil) and (Cardinal(Result) <= capacity) then
            Move(data[0], output^, Result);
    except
        on E: Exception do
        begin
            set_error(E.ClassName + ': ' + E.Message);
            Result := c_err_exception;
        end;
    end;
end;

function cassotis_core_model_state(timeout_ms: LongInt): LongInt; cdecl;
begin
    try
        if g_service = nil then
        begin
            set_error('engine is not open');
            Exit(c_err_state);
        end;
        Result := g_service.ModelState(timeout_ms);
        if Result < 0 then
            set_error(g_service.ModelError);
    except
        on E: Exception do
        begin
            set_error(E.ClassName + ': ' + E.Message);
            Result := c_err_exception;
        end;
    end;
end;

function cassotis_core_begin_poll: QWord; cdecl;
begin
    Result := 0;
    EnterCriticalSection(g_interrupt_lock);
    try
        try
            if g_interrupt_target <> nil then Result := g_interrupt_target.RegisterPoll;
        except Result := 0; end;
    finally LeaveCriticalSection(g_interrupt_lock); end;
end;

procedure cassotis_core_end_poll(ticket: QWord); cdecl;
begin
    EnterCriticalSection(g_interrupt_lock);
    try
        if g_interrupt_target <> nil then g_interrupt_target.EndPoll(ticket);
    finally LeaveCriticalSection(g_interrupt_lock); end;
end;

function cassotis_core_interrupt_poll(ticket: QWord): LongInt; cdecl;
begin
    Result := 0;
    EnterCriticalSection(g_interrupt_lock);
    try
        if g_interrupt_target <> nil then Result := Ord(g_interrupt_target.InterruptPoll(ticket, False));
    finally LeaveCriticalSection(g_interrupt_lock); end;
end;

function cassotis_core_try_interrupt: LongInt; cdecl;
begin
    Result := 0;
    EnterCriticalSection(g_interrupt_lock);
    try
        try
            if g_interrupt_target <> nil then
                Result := Ord(g_interrupt_target.InterruptCharLmPass);
        except
            Result := 0;
        end;
    finally
        LeaveCriticalSection(g_interrupt_lock);
    end;
end;

procedure cassotis_core_interrupt; cdecl;
begin
    cassotis_core_try_interrupt;
end;

procedure cassotis_core_close; cdecl;
begin
    try
        EnterCriticalSection(g_interrupt_lock);
        g_interrupt_target := nil;
        LeaveCriticalSection(g_interrupt_lock);
        g_pending_request := nil;
        g_pending_reply := nil;
        FreeAndNil(g_dispatcher);
        FreeAndNil(g_service);
    except
        on E: Exception do
            set_error(E.ClassName + ': ' + E.Message);
    end;
end;

initialization
    InitCriticalSection(g_interrupt_lock);
finalization
    DoneCriticalSection(g_interrupt_lock);
end.
