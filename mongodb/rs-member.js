// 이 멤버를 primary 의 멤버 목록에 넣거나 (action = "join") 뺀다 ("leave"). 이미 그 상태면 아무것도 하지 않는다.
// primary 가 아직 없거나 초기화 전일 수 있어 될 때까지 재시도한다. leave 의 시간 상한은 entrypoint.sh 가 둔다.
// 인증은 모든 멤버가 이미 가진 keyFile 의 내부 계정 (__system) 으로 한다. 관리자 비밀번호를 이 호스트에 두지 않기 위해서다.
const self = process.env.MONGO_MEMBER_ADDR;
// mongod 는 keyFile 의 공백을 빼고 읽는다.
const key = fs.readFileSync("/etc/mongo-keyfile", "utf8").replace(/\s/g, "");

const apply = () => {
  const conn = new Mongo("mongodb://" + process.env.MONGO_PRIMARY_ADDR + "/?directConnection=true&serverSelectionTimeoutMS=5000");
  try {
    conn.getDB("local").auth("__system", key);
    const admin = conn.getDB("admin");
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
  } finally {
    conn.close();
  }
};

let last;
for (;;) {
  try {
    print("rs-member " + action + " " + self + ": " + apply());
    break;
  } catch (e) {
    if (e.message !== last) print("rs-member " + action + " " + self + ": retrying: " + e.message);
    last = e.message;
    sleep(2000);
  }
}
