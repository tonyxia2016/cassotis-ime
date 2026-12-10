#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface TabRowsProbe : NSObject
+ (NSString *)runModel:(NSString *)directory requests:(NSString *)path label:(NSString *)label;
@end
NS_ASSUME_NONNULL_END
