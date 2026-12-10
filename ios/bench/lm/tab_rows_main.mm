// macOS command-line entry point for the same native benchmark as the iOS host.
#import "TabRowsProbe.h"
#include <cstdio>

int main(int argc, char** argv) {
    if (argc != 4) {
        std::fprintf(stderr, "usage: tab-rows MODEL_DIRECTORY REQUESTS.tsv LABEL\n");
        return 2;
    }
    @autoreleasepool {
        NSString* json = [TabRowsProbe runModel:@(argv[1]) requests:@(argv[2]) label:@(argv[3])];
        if (!json) return 1;
        std::puts(json.UTF8String);
        NSData* data = [json dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary* report = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        return report[@"tab_rows"] ? 0 : 1;
    }
}
