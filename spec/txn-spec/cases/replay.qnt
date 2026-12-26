// Concretizable on one TiKV store: timestamp publication is tested separately.

module replay2PC {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)), MODE = Map(1 -> "2pc"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module replayAsync {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module replayOne {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)), MODE = Map(1 -> "one"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module replayFallback {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 1, MAX_TS = 4).* from "../models/txn"
}

module replayOneFallback {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)), MODE = Map(1 -> "one"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 1, MAX_TS = 4).* from "../models/txn"
}

// Smallest runtime instance that distinguishes aggregation of multiple reports.
module replayAsyncThreeKeys {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2, 3), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2, 3)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}
