#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface HGFilterRules : NSObject
- (nullable instancetype)initWithList:(NSString *)list deferred:(BOOL)deferred error:(NSError **)error;
- (BOOL)blocks:(NSString *)url source:(NSString *)source type:(NSString *)type;
- (NSString *)stylesForURL:(NSString *)url;
@end
NS_ASSUME_NONNULL_END
