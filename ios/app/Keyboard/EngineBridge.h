#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Objective-C face of EngineClient + replay.cpp for the Swift keyboard. Every
// instance method must run on the one engine thread (see cassotis_core.h);
// the class methods are safe anywhere.
// A selectable word as it was published, including the page of a scrolled row.
@interface CassotisCandidateChoice : NSObject
@property(nonatomic, readonly) NSString *text;
@end

@interface CassotisKeyResult : NSObject
@property(nonatomic, copy) NSString *preedit;
@property(nonatomic, copy) NSString *commit;
@property(nonatomic, copy) NSArray<NSString *> *candidates;
@property(nonatomic, copy) NSArray<CassotisCandidateChoice *> *choices;
@property(nonatomic) BOOL handled;
@property(nonatomic) uint8_t predictionMode;
@property(nonatomic) uint64_t predictionToken;
@property(nonatomic) uint64_t revision;
// The engine has more for this key: poll when idle (char_lm_deferred).
@property(nonatomic) BOOL pending;
// The engine's candidate page and page count: more pages follow when
// pages > page + 1 (candidatesFrom:count:end: reads them).
@property(nonatomic) int32_t page;
@property(nonatomic) int32_t pages;
// The highlighted candidate on that page (what space takes), or -1.
@property(nonatomic) int32_t selected;
// The engine's lookup key for these candidates: a poll that re-ranks what is drawn
// has the same one.
@property(nonatomic, copy) NSString *query;
// The one Tab completion macOS shows under its candidates (a longer word, the rest
// of a sentence, a poem's next line), on one line; empty when there is none.
// acceptCompletion takes it. predicted: the engine guessed text not typed yet
// (macOS draws that in the accent colour), rather than joining typed words.
@property(nonatomic, copy) NSString *completion;
@property(nonatomic) BOOL completionPredicted;
// With the engine's debug mode on: the left context it ranked with, and whether
// the host reported any. Test runs read these; typing never turns debug on.
@property(nonatomic, copy) NSString *debugContext;
@property(nonatomic) BOOL debugContextReported;
@end

// The settings a keyboard shows (the engine's State; the engine saves all but the
// mode in its data directory, macOS keeps the mode per application). The iOS
// keyboard is simplified Chinese only, so the dictionary variant is left alone.
@interface CassotisSettings : NSObject
@property(nonatomic) int32_t inputMode;        // 0 Chinese, 1 English
@property(nonatomic) BOOL fullWidth;
@property(nonatomic) BOOL chinesePunctuation;
@property(nonatomic) BOOL predictionEnabled;
@property(nonatomic) BOOL autoEnglish;         // an uppercase letter starts English
@property(nonatomic) int32_t scheme;           // 0 full pinyin, 1–6 shuangpin (TncPinyinInputScheme)
@property(nonatomic) uint32_t fuzzyRules;      // TncFuzzyPinyinRule bits; fuzzy is on when any is set
@end

@interface EngineBridge : NSObject
+ (uint64_t)footprint;
+ (uint64_t)taskEnergyNanojoules;
+ (uint64_t)footprintPeak;
+ (uint64_t)available;
- (void)beginModelCounters;
- (NSDictionary *)endModelCounters;
// Before the engine opens; see cassotis_core_set_option.
+ (void)setOption:(NSString *)name value:(int32_t)value;
// cassotis_core_interrupt: safe on any thread while the engine thread polls.
+ (void)interrupt;
+ (uint64_t)beginPoll;
+ (void)endPoll:(uint64_t)ticket;
+ (void)interruptPoll:(uint64_t)ticket;
// Applies the keyboard's memory policy, then any cache=/sqlite=/mmap=/ondemand=/
// prewarm= overrides from a run's options; lm=0 opens the engine without the
// character LM, defer=0 ranks with it inside every key instead of on the next
// poll (char_lm_deferred), async=0 turns off the Tab completion's model work in
// the background (char_lm_async), det=1 sets deterministic_search.
+ (void)applyMemoryPolicy:(NSDictionary<NSString *, NSString *> *)options;
// Returns nil on success, otherwise the error text.
- (nullable NSString *)openDictionary:(NSString *)dictionary
                       userDictionary:(NSString *)userDictionary
                            resources:(NSString *)resources
                                 data:(NSString *)data;
- (CassotisKeyResult *)observePrediction:(uint64_t)token epoch:(uint64_t)epoch sequence:(uint64_t)sequence
                                leftText:(NSString *)text;
- (CassotisKeyResult *)choosePrediction:(uint64_t)token epoch:(uint64_t)epoch sequence:(uint64_t)sequence
                               revision:(uint64_t)revision slot:(int32_t)slot expected:(NSString *)expected;
- (void)cancelPrediction:(uint64_t)token epoch:(uint64_t)epoch sequence:(uint64_t)sequence;
- (CassotisKeyResult *)pressText:(NSString *)text;
- (CassotisKeyResult *)pressSpecial:(uint16_t)special;
// Takes the result's completion: the key macOS does it with, Tab or ` as the
// engine's settings say.
- (CassotisKeyResult *)acceptCompletion;
// The candidates of the last result, then the pages after it, as one list that
// scrolls: candidates start..start+count, reading pages from the engine as
// needed (read-only, so space still takes the first one and the deferred
// model ranking still applies). end: nothing after these.
- (NSArray<CassotisCandidateChoice *> *)candidatesFrom:(int32_t)start count:(int32_t)count revision:(uint64_t)revision end:(BOOL *)end;
// The engine verifies the exact word and reading that were visible when touched.
- (nullable CassotisKeyResult *)selectChoice:(CassotisCandidateChoice *)choice;
// The text before the caret, for context ranking and learning; nil when the
// host does not report it (a secure field, say), which clears the old one.
- (void)setLeftContext:(nullable NSString *)text;
// Whether the last result left a composition open, as the engine sees it. The
// main thread's copy lags while keys are queued.
@property(nonatomic, readonly) BOOL composing;
// Whether a digit would pick a candidate now (composing, 1–9 select). A digit on
// the screen is meant as a digit, so the keyboard commits the composition first;
// quick input that reads digits (selection keys abcd or none) keeps them.
@property(nonatomic, readonly) BOOL digitsSelect;
// precedingDigit: the ASCII digit before the caret, or 0, so that '.' after a
// digit stays a decimal point (decimal_period_after_digit).
- (CassotisKeyResult *)pressText:(NSString *)text precedingDigit:(uint16_t)digit;
// Commits what is composed, as macOS does when focus moves: space until nothing
// is left. The result's commit holds all of it; nil when nothing was composed.
- (nullable CassotisKeyResult *)commitComposition;
// The engine's input mode: 0 Chinese, 1 English; -1 when it cannot say.
- (int32_t)inputMode;
// Switches it; the engine drops the composition, so commit that first.
- (void)setInputMode:(int32_t)mode;
- (void)resetComposition;
// The candidates of the last key, ranked with the character LM; handled is NO
// when there is nothing new (a newer key, or nothing was pending).
- (CassotisKeyResult *)poll;
- (void)trim:(int32_t)level;
// The engine's debug mode (a saved setting): results then carry debugContext.
- (void)setDebugMode:(BOOL)on;
// nil when the engine cannot say.
- (nullable CassotisSettings *)settings;
// Saves them; the engine drops the composition when the mode, scheme or fuzzy
// rules change, so commit that first. NO when the engine refused.
- (BOOL)applySettings:(CassotisSettings *)settings;
// Empties the user dictionary: everything learned is gone.
- (BOOL)clearLearning;
// iCloud sync merged other devices' learning into the user dictionary: the engine
// rereads it. A composition in progress stays.
- (BOOL)userDataChanged;
// A transition release under the old ID exports to the common App Group. The
// current keyboard imports that on-device snapshot once. Called on its engine thread.
+ (BOOL)migrateGroupDictionary:(NSString *)group dictionary:(NSString *)dictionary;

// The custom phrases (macOS: 设置 → 自定义短语), which the engine saves with its
// settings. The keyboard has no list to edit them in; they come from the JSON macOS
// exports, a list of [abbreviation, text] pairs. -1 when the engine cannot say.
- (int32_t)phraseCount;
// Adds the phrases in json after the engine's, by the rules macOS imports with
// (macos/src/common/nc_custom_phrases.pas): all or none. One the engine already has,
// the same abbreviation and text, is skipped, so importing a list again adds only
// what is new. nil when that worked (added: how many were new), otherwise why not,
// in words for the user.
- (nullable NSString *)importPhrases:(NSString *)json added:(int32_t *)added;
// Removes every custom phrase. NO when the engine refused.
- (BOOL)clearPhrases;
// cassotis_core_model_state: starts the character LM's load and waits up to
// timeoutMs; 1 ready, 0 loading, -1 none (modelError says why). The next
// replay reports the answer and the wait.
- (int32_t)waitForModel:(uint32_t)timeoutMs;
- (NSString *)modelError;
// Runs replay.cpp and returns its JSON. onKey runs on the engine thread after
// every key with the result; onSample lets the caller stop the run.
- (NSString *)replayCorpus:(NSString *)corpus
                     label:(NSString *)label
                   maxKeys:(uint32_t)maxKeys
                maxSeconds:(uint64_t)maxSeconds
                 paceMicros:(uint32_t)paceMicros
                sampleEvery:(uint32_t)sampleEvery
                useContext:(BOOL)useContext
                      loop:(BOOL)loop
                      poll:(BOOL)poll
                 digestPath:(nullable NSString *)digestPath
                     onKey:(void (^_Nullable)(CassotisKeyResult *result))onKey
                  onSample:(BOOL (^_Nullable)(uint32_t keys, double seconds, uint64_t footprint, uint64_t available))onSample;
@end

NS_ASSUME_NONNULL_END
