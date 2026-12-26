// Queries over the unchanged txn.qnt. A violation of notTarget is a witness.
module sameCommitTs {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2),
    MUTATIONS = Map(1 -> Set(1), 2 -> Set(2)),
    MODE = Map(1 -> "async", 2 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 3, MAX_TS = 3).* from "../models/txn"
  val target = committed(1, 1) and committed(2, 2)
    and committedTs(1, 1) == committedTs(2, 2)
  val notTarget = not(target)
  run witnessTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(2, 2)).then(receivePrewrite(2, 2))
    .then(decideAsync(1)).then(decideAsync(2))
    .then(commit(1, 1, 3)).then(commit(2, 2, 3))
    .expect(target and safety)
}

module pendingSecondary {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1), MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "2pc"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  val target = committed(1, 1) and prepared(1, 2) and not(committed(1, 2))
  val notTarget = not(target)
  run witnessTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(requestCommit(1, 2)).then(commit(1, 1, 2))
    .expect(target and safety)
}
