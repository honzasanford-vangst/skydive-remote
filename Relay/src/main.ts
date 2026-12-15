import { createRelay } from './relay.ts';

const token = process.env.RELAY_TOKEN ?? '';
const port = Number(process.env.PORT ?? 8080);
let relay;
try {
  relay = createRelay({ token });
} catch (error) {
  console.error(String((error as Error).message));
  process.exit(1);
}
relay.server.listen(port, () => console.log(`relay listening on port ${port}`));
const stop = () => relay.close().then(() => process.exit(0));
process.on('SIGTERM', stop);
process.on('SIGINT', stop);
