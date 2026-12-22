// 이 멤버를 primary 의 멤버 목록에 넣거나 (action = "join") 뺀다 ("leave"). 이미 그 상태면 아무것도 하지 않는다.
// primary 가 아직 없거나 초기화 전일 수 있어 될 때까지 재시도한다. leave 의 시간 상한은 entrypoint.sh 가 둔다.
// 인증은 모든 멤버가 이미 가진 keyFile 의 내부 계정 (__system) 으로 한다. 관리자 비밀번호를 이 호스트에 두지 않기 위해서다.
const self = process.env.MONGO_MEMBER_ADDR;
// mongod 는 keyFile 의 공백을 빼고 읽는다. 단일 키 keyFile 만 지원한다 (키가 여러 개인 YAML 목록은 인증에 실패한다).
const key = fs.readFileSync("/etc/mongo-keyfile", "utf8").replace(/\s/g, "");

const withAdmin = fn => {
  const conn = new Mongo("mongodb://" + process.env.MONGO_PRIMARY_ADDR + "/?directConnection=true&serverSelectionTimeoutMS=5000");
  try {
    conn.getDB("local").auth("__system", key);
    // mongosh 는 return 하는 호출의 완료를 기다리지 않는다. 변수로 받아야 끝난 뒤에 접속을 닫는다.
    const result = fn(conn.getDB("admin"));
    return result;
  } finally {
    conn.close();
  }
};

const apply = admin => {
  const cfg = admin.runCommand({replSetGetConfig: 1}).config;
  const me = cfg.members.find(m => m.host === self);
  if (action === "leave") {
    if (!me) return "not in the member list";
    cfg.members = cfg.members.filter(m => m !== me);
  } else {
    if (me && me.votes === 0 && me.priority === 0) return "already a non-voting member";
    // votes 0: 이 멤버가 죽어도 primary 가 정족수를 잃지 않는다.
    if (me) Object.assign(me, {votes: 0, priority: 0});
    else cfg.members.push({_id: Math.max(...cfg.members.map(m => m._id)) + 1, host: self, votes: 0, priority: 0});
  }
  cfg.version++;
  admin.runCommand({replSetReconfig: cfg});
  return "done";
};

let last;
for (;;) {
  try {
    print("rs-member " + action + " " + self + ": " + withAdmin(apply));
    break;
  } catch (e) {
    if (e.message !== last) print("rs-member " + action + " " + self + ": retrying: " + e.message);
    last = e.message;
    sleep(2000);
  }
}

// 목록에 들어가도 주소나 replica set 이름이 틀리면 복제되지 않는다. primary 가 이 멤버를 정상으로 보는지 60초까지 확인한다.
// 초기 동기화가 길 수 있어 실패해도 경고만 남긴다.
if (action === "join") {
  let state, reason;
  for (let i = 0; i < 30 && !state; i++) {
    if (i) sleep(2000);
    try {
      const me = withAdmin(admin => admin.runCommand({replSetGetStatus: 1})).members.find(m => m.name === self);
      // STARTUP: 응답은 하지만 설정을 아직 받지 못했다. 이 멤버가 primary 의 주소에 닿지 못하면 여기서 멈춘다.
      if (me && me.health === 1 && me.stateStr !== "STARTUP") state = me.stateStr;
      else reason = me ? me.lastHeartbeatMessage || me.stateStr : "not in the member list";
    } catch (e) {
      reason = e.message;
    }
  }
  print("rs-member join " + self + ": " + (state ? "joined: " + state : "warning: not reachable from the primary: " + reason));
}
