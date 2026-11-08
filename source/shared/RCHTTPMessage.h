#ifndef RC_HTTP_MESSAGE_H
#define RC_HTTP_MESSAGE_H
#include <stddef.h>
#include "RCError.h"
#define RC_HTTP_HEADER_LIMIT (32U * 1024U)
#define RC_HTTP_BODY_LIMIT (32U * 1024U * 1024U)
#define RC_HTTP_FIELD_LIMIT 128

typedef struct { char *name; char *value; } RCHTTPField;
typedef struct {
  char *method;
  char *target;
  int status;
  RCHTTPField fields[RC_HTTP_FIELD_LIMIT];
  size_t fieldCount;
  unsigned char *body;
  size_t length;
} RCHTTPMessage;
/* Per-request, not internally synchronized. Own all strings/body; initialize
   to zero and clear after use. Read/write borrow the socket and never close it. */
void RCHTTPMessageClear(RCHTTPMessage *message);
/* Borrowed until the message is cleared. Add/append copy their inputs. */
const char *RCHTTPHeader(const RCHTTPMessage *message, const char *name);
int RCHTTPAddHeader(RCHTTPMessage *, const char *, const char *);
int RCHTTPAppendBody(RCHTTPMessage *, const void *, size_t);
/* Bounded HTTP/1.x, one request per connection. Return an HTTP error status
   or zero. Accepts Content-Length/chunked, rejects ambiguous framing/trailers. */
int RCHTTPReadRequest(int socket, RCHTTPMessage *request);
int RCHTTPWriteResponse(int socket, const RCHTTPMessage *, int headOnly);
int RCHTTPIsHopHeader(const RCHTTPMessage *, const char *name);
#endif
