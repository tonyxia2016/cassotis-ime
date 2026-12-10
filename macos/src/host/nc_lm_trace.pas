unit nc_lm_trace;
{$mode delphiunicode}
{$H+}
interface
uses Dynlibs;
type
    TncLmTraceId = packed record
        service, context, instance, generation, key_seq, kind, task_seq: QWord;
    end;
const
    lm_edit = 1; lm_poll = 2; lm_tab = 3; lm_one_key = 4;
var nc_lm_tracing: Boolean;
threadvar nc_lm_current: TncLmTraceId;
function nc_lm_next_id: QWord;
function nc_lm_trace_id(service, context, instance, generation, key_seq, kind: QWord): TncLmTraceId;
procedure nc_lm_event(const id: TncLmTraceId; const event: ShortString; value: QWord = 0);
procedure nc_lm_trace_native(module: TLibHandle);
procedure nc_lm_write_line(const text: UTF8String);
implementation
uses BaseUnix, SysUtils, nc_platform_compat, nc_lm_runtime;
var serial: Int64;
procedure nc_lm_write_line(const text: UTF8String);
var line: UTF8String;
begin
    // A native worker can write the same descriptor concurrently. Emit the
    // complete record in one system call, including the newline.
    line := text + #10;
    fpWrite(2, line[1], Length(line));
end;
function nc_lm_next_id: QWord;
begin
    Result := InterlockedIncrement64(serial);
end;
function nc_lm_trace_id(service, context, instance, generation, key_seq, kind: QWord): TncLmTraceId;
begin
    Result.service := service;
    Result.context := context;
    Result.instance := instance;
    Result.generation := generation;
    Result.key_seq := key_seq;
    Result.kind := kind;
    Result.task_seq := nc_lm_next_id;
end;
procedure nc_lm_event(const id: TncLmTraceId; const event: ShortString; value: QWord);
var line: UTF8String;
begin
    if not nc_lm_tracing then Exit;
    line := UTF8Encode(Format('lm_task_v1 svc=%u ctx=%u inst=%u gen=%u key=%u kind=%u task=%u event=%s t_ms=%u value=%u',
        [id.service, id.context, id.instance, id.generation, id.key_seq, id.kind, id.task_seq,
         UnicodeString(event), nc_monotonic_tick_ms, value]));
    nc_lm_write_line(line);
end;
procedure nc_lm_trace_native(module: TLibHandle);
type TSetId = procedure(const id: Pointer); cdecl;
var set_id: TSetId;
begin
    if not nc_lm_tracing then Exit;
    set_id := TSetId(nc_lm_symbol(module, 'nc_lm_trace_id_v1'));
    if Assigned(set_id) then set_id(@nc_lm_current);
end;
initialization
    nc_lm_tracing := GetEnvironmentVariable('CASSOTIS_LM_TRACE') = '1';
end.
