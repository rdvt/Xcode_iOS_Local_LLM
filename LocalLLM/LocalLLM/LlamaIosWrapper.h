#ifndef LlamaIosWrapper_h
#define LlamaIosWrapper_h

#import <Foundation/Foundation.h>

typedef void (^LlamaTokenCallback)(NSString* _Nonnull token);
typedef void (^LlamaProgressCallback)(double progress);

NS_ASSUME_NONNULL_BEGIN

@interface LlamaIosWrapper : NSObject

- (void)loadModelAtPath:(NSString*)path
               nThreads:(int)nThreads
            contextSize:(int)contextSize
             nGpuLayers:(int)nGpuLayers
       progressCallback:(LlamaProgressCallback)progressCallback;

- (void)generateWithPrompt:(NSString*)prompt
                 maxTokens:(int)maxTokens
               temperature:(double)temperature
                      topP:(double)topP
                      topK:(int)topK
                      minP:(double)minP
                  typicalP:(double)typicalP
             repeatPenalty:(double)repeatPenalty
         frequencyPenalty:(double)frequencyPenalty
          presencePenalty:(double)presencePenalty
              repeatLastN:(int)repeatLastN
                 mirostat:(int)mirostat
              mirostatTau:(double)mirostatTau
              mirostatEta:(double)mirostatEta
                     seed:(long long)seed
          penalizeNewline:(BOOL)penalizeNewline
            tokenCallback:(LlamaTokenCallback)tokenCallback;

- (void)stop;
- (void)freeModel;
- (BOOL)isModelLoaded;
- (int)tokensUsed;
- (int)contextSize;
- (void)clearContext;
- (void)setSystemPromptLength:(int)length;

@end

NS_ASSUME_NONNULL_END

#endif
