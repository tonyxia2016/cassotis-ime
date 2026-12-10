unit nc_lm_work;
{$mode delphiunicode}
{$H+}

interface

uses SysUtils, SyncObjs, Generics.Collections, nc_lm_trace;

type
    TncLmOutcome = (lm_success, lm_unchanged, lm_failed, lm_replaced);
    IncLmJob = interface
        ['{13003C15-BBE8-48B9-97A5-89D4A46B13C7}']
        function Instance: QWord;
        function Sequence: QWord;
        function Flag: PLongInt;
        procedure Cancel;
    end;
    TncBindCancel = function(flag: PLongInt): PLongInt; cdecl;
    // One unclaimed job per worker. Each active instance owns its own expected
    // sequence and terminal result. Workers hold their job until publication.
    TncLmMailbox<TTask, TFinished> = class
    private type
        TSlot = record
            job: IncLmJob;
            ready: Boolean;
            outcome: TncLmOutcome;
            value: TFinished;
        end;
    private
        slots: TDictionary<QWord, TSlot>;
        lock: TCriticalSection;
        pending: IncLmJob;
        payload: TTask;
    public
        constructor Create;
        destructor Destroy; override;
        procedure Put(const job: IncLmJob; const task: TTask);
        function Claim(out task: TTask): Boolean;
        procedure Finish(const job: IncLmJob; const value: TFinished; outcome: TncLmOutcome);
        function Take(instance, sequence: QWord; out value: TFinished; out outcome: TncLmOutcome): Boolean;
        procedure Invalidate(instance: QWord);
        procedure Clear;
    end;
function nc_lm_job(instance, sequence: QWord): IncLmJob; overload;
function nc_lm_job(instance, sequence: QWord; const trace: TncLmTraceId): IncLmJob; overload;
function nc_lm_cancelled: Boolean; inline;
var nc_lm_cancel_background, nc_lm_cancel_foreground: Boolean;
threadvar nc_lm_flag: PLongInt;

implementation

type
    TJob = class(TInterfacedObject, IncLmJob)
        id, seq: QWord;
        cancelled: LongInt;
        trace: TncLmTraceId;
        function Instance: QWord;
        function Sequence: QWord;
        function Flag: PLongInt;
        procedure Cancel;
    end;

function TJob.Instance: QWord;
begin
    Result := id;
end;

function TJob.Sequence: QWord;
begin
    Result := seq;
end;

function TJob.Flag: PLongInt;
begin
    Result := @cancelled;
end;

procedure TJob.Cancel;
begin
    if (InterlockedExchange(cancelled, 1) = 0) and nc_lm_tracing and (trace.task_seq <> 0) then
        nc_lm_event(trace, 'invalidated');
end;

function nc_lm_job(instance, sequence: QWord): IncLmJob;
begin
    Result := nc_lm_job(instance, sequence, Default(TncLmTraceId));
end;

function nc_lm_job(instance, sequence: QWord; const trace: TncLmTraceId): IncLmJob;
var job: TJob;
begin
    job := TJob.Create;
    job.id := instance;
    job.seq := sequence;
    job.trace := trace;
    Result := job;
end;

function nc_lm_cancelled: Boolean;
begin
    Result := (nc_lm_flag <> nil) and (InterlockedCompareExchange(nc_lm_flag^, 0, 0) <> 0);
end;

constructor TncLmMailbox<TTask, TFinished>.Create;
begin
    inherited Create;
    lock := TCriticalSection.Create;
    slots := TDictionary<QWord, TSlot>.Create;
end;

destructor TncLmMailbox<TTask, TFinished>.Destroy;
begin
    Clear;
    slots.Free;
    lock.Free;
    inherited;
end;

procedure TncLmMailbox<TTask, TFinished>.Put(const job: IncLmJob; const task: TTask);
var slot: TSlot;
begin
    lock.Acquire;
    try
        if (pending <> nil) and slots.TryGetValue(pending.Instance, slot) then
        begin
            pending.Cancel;
            slot.ready := True;
            slot.outcome := lm_replaced;
            slots.AddOrSetValue(pending.Instance, slot);
        end;
        if slots.TryGetValue(job.Instance, slot) then slot.job.Cancel;
        slot := Default(TSlot);
        slot.job := job;
        slots.AddOrSetValue(job.Instance, slot);
        pending := job;
        payload := task;
    finally
        lock.Release;
    end;
end;

function TncLmMailbox<TTask, TFinished>.Claim(out task: TTask): Boolean;
begin
    lock.Acquire;
    try
        Result := pending <> nil;
        task := payload;
        payload := Default(TTask);
        pending := nil;
    finally
        lock.Release;
    end;
end;

procedure TncLmMailbox<TTask, TFinished>.Finish(const job: IncLmJob; const value: TFinished; outcome: TncLmOutcome);
var slot: TSlot;
begin
    lock.Acquire;
    try
        if not slots.TryGetValue(job.Instance, slot) or (slot.job.Sequence <> job.Sequence) or slot.ready then Exit;
        slot.value := value;
        slot.outcome := outcome;
        slot.ready := True;
        slots.AddOrSetValue(job.Instance, slot);
    finally
        lock.Release;
    end;
end;

function TncLmMailbox<TTask, TFinished>.Take(instance, sequence: QWord; out value: TFinished; out outcome: TncLmOutcome): Boolean;
var slot: TSlot;
begin
    value := Default(TFinished);
    outcome := lm_unchanged;
    lock.Acquire;
    try
        Result := slots.TryGetValue(instance, slot) and (slot.job.Sequence = sequence) and slot.ready;
        if Result then
        begin
            value := slot.value;
            outcome := slot.outcome;
            slots.Remove(instance);
        end;
    finally
        lock.Release;
    end;
end;

procedure TncLmMailbox<TTask, TFinished>.Invalidate(instance: QWord);
var slot: TSlot;
begin
    lock.Acquire;
    try
        if not slots.TryGetValue(instance, slot) then Exit;
        slot.job.Cancel;
        if (pending <> nil) and (pending.Instance = instance) then
        begin
            pending := nil;
            payload := Default(TTask);
        end;
        slots.Remove(instance);
    finally
        lock.Release;
    end;
end;

procedure TncLmMailbox<TTask, TFinished>.Clear;
var slot: TSlot;
begin
    lock.Acquire;
    try
        for slot in slots.Values do slot.job.Cancel;
        slots.Clear;
        pending := nil;
        payload := Default(TTask);
    finally
        lock.Release;
    end;
end;

initialization
    // The production comparisons found no repeatable latency gain from
    // deep cancellation. Mailbox ownership is checked under both policies.
    nc_lm_cancel_background := GetEnvironmentVariable('CASSOTIS_LM_CANCEL_BACKGROUND') = '1';
    nc_lm_cancel_foreground := GetEnvironmentVariable('CASSOTIS_LM_CANCEL_FOREGROUND') = '1';
end.
