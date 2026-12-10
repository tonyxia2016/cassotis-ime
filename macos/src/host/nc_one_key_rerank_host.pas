unit nc_one_key_rerank_host;

{$codepage utf8}
{$mode delphiunicode}
{$H+}

interface

uses Classes, SyncObjs, nc_types, nc_char_lm, nc_engine_intf, nc_lm_trace, nc_lm_work;

type
    TncOneKeyRerankTask = record
        dictionary_variant: TncDictionaryVariant;
        context_id, context_instance_id, generation_id: QWord;
        trace: TncLmTraceId;
        job: IncLmJob;
        request: TncOneKeyRerankRequest;
    end;

    TncOneKeyRerankFinished = record
        task: TncOneKeyRerankTask;
        chosen: Integer;
        changed: Boolean;
    end;

    TncOneKeyRerankHost = class;
    TncOneKeyRerankWorker = class(TThread)
    private
        FOwner: TncOneKeyRerankHost;
    protected
        procedure Execute; override;
    public
        constructor Create(const owner: TncOneKeyRerankHost);
    end;

    { Work for an instance may only complete its currently expected sequence. }
    TncOneKeyRerankHost = class
    private
        FWakeup: TEvent;
        FWorker: TncOneKeyRerankWorker;
        FModel: IncCharLm;
        FMailbox: TncLmMailbox<TncOneKeyRerankTask,TncOneKeyRerankFinished>;
        procedure WorkerExecute;
    public
        constructor Create(const model: IncCharLm);
        destructor Destroy; override;
        function Enqueue(const task: TncOneKeyRerankTask): Boolean;
        function TryPopFinishedFor(instance, sequence: QWord; out finished: TncOneKeyRerankFinished; out outcome: TncLmOutcome): Boolean;
        procedure Invalidate(instance: QWord);
        procedure Clear;
    end;

implementation

uses SysUtils, nc_char_lm_traditional;

constructor TncOneKeyRerankWorker.Create(const owner: TncOneKeyRerankHost);
begin
    inherited Create(True);
    FOwner := owner;
    FreeOnTerminate := False;
end;

procedure TncOneKeyRerankWorker.Execute;
begin
    FOwner.WorkerExecute;
end;

constructor TncOneKeyRerankHost.Create(const model: IncCharLm);
begin
    inherited Create;
    FMailbox := TncLmMailbox<TncOneKeyRerankTask,TncOneKeyRerankFinished>.Create;
    FWakeup := TEvent.Create(nil, False, False, '');
    FModel := model;
    FWorker := TncOneKeyRerankWorker.Create(Self);
    FWorker.Start;
end;

destructor TncOneKeyRerankHost.Destroy;
begin
    if FWorker <> nil then
    begin
        FMailbox.Clear;
        FWorker.Terminate;
        FWakeup.SetEvent;
        FWorker.WaitFor;
        FWorker.Free;
    end;
    FModel := nil;
    FMailbox.Free;
    FWakeup.Free;
    inherited;
end;

function TncOneKeyRerankHost.Enqueue(const task: TncOneKeyRerankTask): Boolean;
begin
    Result := (task.job <> nil) and (FModel <> nil) and (task.context_id <> 0) and
        (Length(task.request.candidates) >= 2);
    if not Result then Exit;
    FMailbox.Put(task.job, task);
    FWakeup.SetEvent;
end;

procedure TncOneKeyRerankHost.WorkerExecute;
var
    finished: TncOneKeyRerankFinished;
    outcome: TncLmOutcome;
    model: IncCharLm;
begin
    while not FWorker.Terminated do
    begin
        finished := Default(TncOneKeyRerankFinished);
        if not FMailbox.Claim(finished.task) then
        begin
            FWakeup.WaitFor(250);
            Continue;
        end;
        if nc_lm_tracing then
        begin
            nc_lm_current := finished.task.trace;
            nc_lm_event(nc_lm_current, 'start');
        end;
        if nc_lm_cancel_background then nc_lm_flag := finished.task.job.Flag;
        outcome := lm_unchanged;
        finished.chosen := finished.task.request.incumbent;
        try
            model := FModel;
            if finished.task.dictionary_variant = dv_traditional then
                model := nc_traditional_char_lm(model);
            finished.changed := not nc_lm_cancelled and nc_char_lm_choose_completion(model,
                finished.task.request.context, finished.task.request.candidates,
                finished.task.request.incumbent, finished.task.request.typed_units,
                finished.chosen) and (finished.chosen <> finished.task.request.incumbent);
        except
            outcome := lm_failed;
            finished.changed := False;
        end;
        if nc_lm_cancelled then outcome := lm_replaced
        else if finished.changed then outcome := lm_success;
        nc_lm_flag := nil;
        FMailbox.Finish(finished.task.job, finished, outcome);
        if nc_lm_tracing then nc_lm_event(finished.task.trace, 'finish', Ord(outcome));
    end;
end;

function TncOneKeyRerankHost.TryPopFinishedFor(instance, sequence: QWord;
    out finished: TncOneKeyRerankFinished; out outcome: TncLmOutcome): Boolean;
begin
    Result := FMailbox.Take(instance, sequence, finished, outcome);
end;

procedure TncOneKeyRerankHost.Invalidate(instance: QWord);
begin
    FMailbox.Invalidate(instance);
end;

procedure TncOneKeyRerankHost.Clear;
begin
    FMailbox.Clear;
end;


end.
