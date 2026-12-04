unit nc_engine_contract;

{$codepage utf8}
{$mode delphiunicode}
{$H+}

interface

uses
    nc_types;

type
    TncEngineCore = class abstract
    public
        function CreateContext(const context_id: QWord): Boolean; virtual; abstract;
        function DestroyContext(const context_id: QWord): Boolean; virtual; abstract;
        function ResetContext(const context_id: QWord;
            const generation_id: QWord): Boolean; virtual; abstract;
        function SetActive(const context_id: QWord; const active: Boolean;
            const generation_id: QWord): Boolean; virtual; abstract;
        function SetSurrounding(const context_id: QWord; const text: string;
            const cursor_offset: Integer; const generation_id: QWord; const reported: Boolean = True): Boolean;
            virtual; abstract;
        procedure EnablePrediction(const context_id: QWord); virtual;
        function PredictionAction(const context_id, generation_id: QWord;
            operation: TncPredictionOperation; const action: TncPredictionAction): TncEngineResult; virtual;
        function GetState(out state: TncEngineState): Boolean;
            virtual; abstract;
        function SetState(const state: TncEngineState): Boolean;
            virtual; abstract;
        function ClearUserDictionary: Boolean; virtual; abstract;
        { The user dictionary changed outside the engine (iCloud sync). }
        function UserDataChanged: Boolean; virtual;
        function ImportUserWords(const path: string; out entries, imported: Integer): Boolean; virtual;
        function ProcessKey(const context_id: QWord; const generation_id: QWord;
            const key_event: TncKeyEvent): TncEngineResult; virtual; abstract;
        function PollResult(const context_id: QWord;
            const generation_id: QWord): TncEngineResult; virtual;
        function RemoveCandidateVerified(const context_id, generation_id: QWord;
            const candidate_index: Integer; const expected_query, expected_text,
            expected_comment: string): TncEngineResult; virtual;
        function CandidateActionVerified(const context_id, generation_id,
            revision: QWord; const page_index, candidate_index: Integer;
            const remove: Boolean; const expected_query, expected_text,
            expected_comment: string): TncEngineResult; virtual;
        { Copies of pages first_page.. of the list a client shows (revision),
          in candidate_pages; nothing about the composition changes. }
        function CandidatePagesVerified(const context_id, generation_id,
            revision: QWord; const first_page, page_count: Integer): TncEngineResult; virtual;
    end;

implementation

function TncEngineCore.ImportUserWords(const path: string; out entries, imported: Integer): Boolean;
begin
    entries := 0; imported := 0; Result := False;
end;

procedure TncEngineCore.EnablePrediction(const context_id: QWord);
begin
end;

function TncEngineCore.PredictionAction(const context_id, generation_id: QWord;
    operation: TncPredictionOperation; const action: TncPredictionAction): TncEngineResult;
begin
    nc_initialize_engine_result(Result);
end;

function TncEngineCore.UserDataChanged: Boolean;
begin
    Result := False;
end;

function TncEngineCore.CandidateActionVerified(const context_id, generation_id,
    revision: QWord; const page_index, candidate_index: Integer;
    const remove: Boolean; const expected_query, expected_text,
    expected_comment: string): TncEngineResult;
begin
    nc_initialize_engine_result(Result);
    Result.error_code := 3;
    Result.error_text := 'Candidate actions are not supported';
end;

function TncEngineCore.RemoveCandidateVerified(const context_id,
    generation_id: QWord; const candidate_index: Integer;
    const expected_query, expected_text, expected_comment: string): TncEngineResult;
begin
    nc_initialize_engine_result(Result);
    Result.error_code := 3;
    Result.error_text := 'Candidate removal is not supported';
end;

function TncEngineCore.PollResult(const context_id: QWord;
    const generation_id: QWord): TncEngineResult;
begin
    nc_initialize_engine_result(Result);
end;

function TncEngineCore.CandidatePagesVerified(const context_id, generation_id,
    revision: QWord; const first_page, page_count: Integer): TncEngineResult;
begin
    nc_initialize_engine_result(Result);
    Result.error_code := 3;
    Result.error_text := 'Candidate pages are not supported';
end;

end.
