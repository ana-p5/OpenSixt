// Wraps every value a Person 2 service returns, so callers (and the UI) can
// tell real device data apart from simulated demo data, as the hackathon
// rules require mocked or simulated data to be clearly labeled.
export class ContextResult<T> {
  value: T;
  simulated: boolean;
  note: string; // Short human-readable reason, e.g. "stub: fixture data"

  constructor(value: T, simulated: boolean, note: string) {
    this.value = value;
    this.simulated = simulated;
    this.note = note;
  }
}
