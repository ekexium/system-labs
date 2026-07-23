module client {
  import types.* from "./types"

  pure def transactionKeys(client: ClientTxn): Set[int] =
    client.mutations.keys().filter(key =>
      client.mutations.get(key).operation != NoMutationOp)
      .union(client.pipelinedKeys)
}
