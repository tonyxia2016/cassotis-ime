program lm_mailbox_test;
{$mode delphiunicode}{$H+}
uses cthreads, SysUtils, nc_lm_work;
type
    TTask = record job: IncLmJob; value: string; end;
    TMailbox = TncLmMailbox<TTask,string>;
var queue: TMailbox; a,b,old,claimed: TTask; value: string; terminal: TncLmOutcome;
procedure check(ok: Boolean);
begin if not ok then raise Exception.Create('mailbox ownership or terminal mismatch'); end;
function task(instance, seq: QWord; const value: string): TTask;
begin Result.job := nc_lm_job(instance,seq); Result.value:=value; end;
procedure take(const expected: TTask; kind: TncLmOutcome);
begin
    check(queue.Take(expected.job.Instance,expected.job.Sequence,value,terminal));
    check(kind=terminal);
    if kind=lm_success then check(expected.value=value);
    check(not queue.Take(expected.job.Instance,expected.job.Sequence,value,terminal));
end;
begin
    queue:=TMailbox.Create;
    try
        // Manual claim/release is a deterministic barrier at the same mailbox
        // operation used by both workers.
        a:=task(41,1,'A'); b:=task(42,2,'B');
        queue.Put(a.job,a); queue.Put(b.job,b);
        take(a,lm_replaced); check(a.job.Flag^=1);
        check(queue.Claim(claimed)); check(claimed.job=b.job);
        queue.Finish(b.job,b.value,lm_success); take(b,lm_success);
        a:=task(41,3,'A'); b:=task(42,4,'B');
        queue.Put(a.job,a); check(queue.Claim(claimed)); queue.Finish(a.job,a.value,lm_success);
        queue.Put(b.job,b); check(queue.Claim(claimed)); queue.Finish(b.job,b.value,lm_success);
        take(b,lm_success); take(a,lm_success);
        old:=task(41,5,'late'); a:=task(41,6,'current');
        queue.Put(old.job,old); check(queue.Claim(claimed)); queue.Put(a.job,a);
        queue.Finish(old.job,old.value,lm_success);
        check(not queue.Take(41,5,value,terminal)); check(not queue.Take(41,6,value,terminal));
        check(queue.Claim(claimed)); queue.Finish(a.job,a.value,lm_success); take(a,lm_success);
        old:=task(41,7,'destroyed'); b:=task(43,8,'reopened');
        queue.Put(old.job,old); check(queue.Claim(claimed)); queue.Invalidate(41);
        queue.Put(b.job,b); queue.Finish(old.job,old.value,lm_success);
        check(not queue.Take(41,7,value,terminal)); check(queue.Claim(claimed));
        queue.Finish(b.job,'',lm_unchanged); take(b,lm_unchanged);
    finally queue.Free; end;
    WriteLn('pending replacement, unconsumed completion, late publication, reset and instance reuse passed');
end.
