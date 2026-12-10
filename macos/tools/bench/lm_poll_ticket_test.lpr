program lm_poll_ticket_test;
{$mode delphiunicode}{$H+}
uses cthreads, SysUtils, nc_types, nc_cache_policy, nc_engine_service;
var
    service: TncEngineService;
    key: TncKeyEvent;
    reply: TncEngineResult;
    ticket, old: QWord;
    generation: QWord = 1;
procedure check(condition: Boolean; const message_text: string);
begin
    if not condition then raise Exception.Create(message_text);
end;
procedure edit(const letter: string);
begin
    Inc(generation);
    key := Default(TncKeyEvent);
    key.text := letter;
    reply := service.ProcessKey(41, generation, key);
    check(reply.handled and reply.async_pending, 'edit did not schedule a model pass');
end;
begin
    if ParamCount <> 2 then Halt(2);
    g_char_lm_deferred := True;
    service := TncEngineService.Create(ParamStr(1), ParamStr(2), '');
    try
        check(service.CreateContext(41) and service.SetActive(41, True, generation), 'activate context');
        check(service.ModelState(90000) = 1, 'both model hosts must be ready');
        edit('n');
        old := service.RegisterPoll;
        check(not service.InterruptPoll(old, False), 'pre-dispatch edit counted as running');
        reply := service.PollResult(41, generation);
        check(not reply.handled and not reply.async_pending, 'pre-dispatch edit must suppress the superseded pass');
        service.EndPoll(old);

        edit('u');
        ticket := service.RegisterPoll;
        service.EndPoll(old);
        check(not service.InterruptPoll(old, False), 'old interrupt hit a later ticket');
        check(not service.InterruptPoll(ticket, True), 'foreign pre-dispatch edit counted as running');
        reply := service.PollResult(41, generation);
        check(not reply.handled and reply.async_pending, 'foreign input must preserve this context for retry');
        service.EndPoll(ticket);
        old := ticket;
        ticket := service.RegisterPoll;
        check(not service.InterruptPoll(old, True), 'late interrupt after end');
        reply := service.PollResult(41, generation);
        check(reply.handled and (reply.query_text = 'nu'), 'fresh pass lost its original query');
        service.EndPoll(ticket);
        check(not service.InterruptPoll(ticket, False), 'signal after completion');
    finally
        service.Free;
    end;
    WriteLn('early edit, foreign retry, late unregister and stale poll tickets passed');
end.
