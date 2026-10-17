/// FreeMASTER reply status codes. 0x00..0x7F = success, 0x80..0xFF = error
/// (an error reply carries no data).
const int stsOk = 0x00;
const int stsRecRun = 0x01;
const int stsRecDone = 0x02;
const int stsInvCmd = 0x81;
const int stsCmdCsErr = 0x82;
const int stsCmdTooLong = 0x83;
const int stsRspBuffOvf = 0x84;
const int stsInvBuff = 0x85;
const int stsInvSize = 0x86;
const int stsServBusy = 0x87;
const int stsNotInit = 0x88;
const int stsEAccess = 0x89;

const Map<int, String> kStatusNames = {
  stsOk: 'OK',
  stsRecRun: 'RECRUN',
  stsRecDone: 'RECDONE',
  stsInvCmd: 'INVCMD',
  stsCmdCsErr: 'CMDCSERR',
  stsCmdTooLong: 'CMDTOOLONG',
  stsRspBuffOvf: 'RSPBUFFOVF',
  stsInvBuff: 'INVBUFF',
  stsInvSize: 'INVSIZE',
  stsServBusy: 'SERVBUSY',
  stsNotInit: 'NOTINIT',
  stsEAccess: 'EACCESS',
};

String statusName(int status) => kStatusNames[status] ?? '?';

bool isOkStatus(int status) => status < 0x80;

/// Statuses meaning "your request was too big for my buffer": the reader
/// halves its chunk and retries (Python `read_mem`).
const Set<int> kBufferStatuses = {
  stsCmdTooLong,
  stsRspBuffOvf,
  stsInvBuff,
  stsInvSize,
};

/// Status bit meaning "a length byte follows" in variable-length replies.
/// No read reply uses it, but the reader parses it defensively.
const int stsLengthFollowsBit = 0x40;
