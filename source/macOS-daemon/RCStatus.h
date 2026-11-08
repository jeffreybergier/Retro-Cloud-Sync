#import <Foundation/Foundation.h>
#include "RCWriteJournal.h"
/* One writer: initialize before starting the worker, stop after joining it. */
void RCStatusStart(NSString *configurationPath, NSDictionary *configuration);
void RCStatusPhase(NSString *service, NSString *phase);
/* Listener health/request activity, never a claim of native sync completion. */
void RCStatusProxy(NSString *service, NSString *phase, int response);
void RCStatusProgress(NSString *service, NSUInteger completed, NSUInteger total);
void RCStatusFailure(NSString *service, NSString *code);
void RCStatusFinish(NSString *service, RCWriteJournal *journal, BOOL complete);
/* Download completion is distinct from successful native publication. */
void RCStatusCacheFinish(NSString *service, BOOL complete);
void RCStatusSchedule(unsigned int interval);
void RCStatusStopping(void);
void RCStatusStop(void);
