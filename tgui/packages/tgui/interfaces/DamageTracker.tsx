import { useState } from 'react';
import { useBackend } from '../backend';
import {
  Box,
  Button,
  LabeledList,
  NoticeBox,
  ProgressBar,
  Section,
  Stack,
  Table,
  Tabs,
} from '../components';
import { Window } from '../layouts';

type DamageRow = {
  type: string;
  name: string;
  color: string;
  start: number | null;
  now: number | null;
  taken: number;
  healed: number;
};

type CauseRow = {
  name: string;
  changes: number;
  taken: number;
  healed: number;
};

type Entry = {
  time: string;
  type: string;
  /** Positive is damage taken, negative is healing */
  delta: number;
  part: string | null;
  part_status: string | null;
  health: number;
  proc: string | null;
  cause: string | null;
  cause_type: string | null;
  user: string | null;
};

type Data = {
  name: string;
  stat: string;
  health: number;
  max_health: number;
  start_health: number;
  started: string;
  duration: string;
  change_count: number;
  damage: DamageRow[];
  causes: CauseRow[];
  entries: Entry[];
};

const format = (value: number) => `${Number(value.toFixed(1))}`;

const signed = (value: number) =>
  value > 0 ? `+${format(value)}` : format(value);

export const DamageTracker = (props) => {
  const { act, data } = useBackend<Data>();
  const [tab, setTab] = useState(0);

  return (
    <Window title={`Damage Tracker: ${data.name}`} width={760} height={640}>
      <Window.Content>
        <Stack vertical fill>
          <Stack.Item>
            <Section
              title={data.name}
              buttons={
                <Button
                  icon="rotate"
                  tooltip="Clear everything below and start a new overview from the current state"
                  onClick={() => act('new_overview')}
                >
                  New overview
                </Button>
              }
            >
              <HealthSummary />
            </Section>
          </Stack.Item>
          <Stack.Item>
            <Tabs>
              <Tabs.Tab selected={tab === 0} onClick={() => setTab(0)}>
                Overview
              </Tabs.Tab>
              <Tabs.Tab selected={tab === 1} onClick={() => setTab(1)}>
                Log ({data.change_count})
              </Tabs.Tab>
            </Tabs>
          </Stack.Item>
          <Stack.Item grow>
            {tab === 0 ? <Overview /> : <ChangeLog />}
          </Stack.Item>
        </Stack>
      </Window.Content>
    </Window>
  );
};

const HealthSummary = (props) => {
  const { data } = useBackend<Data>();
  const { health, max_health, start_health } = data;
  const net = health - start_health;

  return (
    <LabeledList>
      <LabeledList.Item label="Status">{data.stat}</LabeledList.Item>
      <LabeledList.Item label="Health">
        <ProgressBar
          value={Math.max(health, 0) / max_health}
          ranges={{
            good: [0.7, Infinity],
            average: [0.3, 0.7],
            bad: [-Infinity, 0.3],
          }}
        >
          {format(start_health)} → {format(health)} / {max_health} (
          {signed(net)})
        </ProgressBar>
      </LabeledList.Item>
      <LabeledList.Item label="Since">
        {data.started} ({data.duration} as of the last change)
      </LabeledList.Item>
      <LabeledList.Item label="Changes">{data.change_count}</LabeledList.Item>
    </LabeledList>
  );
};

const Overview = (props) => {
  const { data } = useBackend<Data>();
  const activeTypes = data.damage.filter(
    (row) => row.taken || row.healed || row.start || row.now,
  );
  const causes = [...data.causes].sort(
    (a, b) => b.taken + b.healed - (a.taken + a.healed),
  );

  return (
    <Section fill scrollable>
      <Section title="By damage type">
        {activeTypes.length === 0 ? (
          <NoticeBox info>No damage at the start or since.</NoticeBox>
        ) : (
          <Table>
            <Table.Row header>
              <Table.Cell>Type</Table.Cell>
              <Table.Cell textAlign="right">Start</Table.Cell>
              <Table.Cell textAlign="right">Now</Table.Cell>
              <Table.Cell textAlign="right">Taken</Table.Cell>
              <Table.Cell textAlign="right">Healed</Table.Cell>
              <Table.Cell textAlign="right">Net</Table.Cell>
            </Table.Row>
            {activeTypes.map((row) => (
              <Table.Row key={row.type} className="candystripe">
                <Table.Cell bold color={row.color}>
                  {row.name}
                </Table.Cell>
                <Table.Cell textAlign="right">
                  {row.start === null ? '-' : format(row.start)}
                </Table.Cell>
                <Table.Cell textAlign="right">
                  {row.now === null ? '-' : format(row.now)}
                </Table.Cell>
                <Table.Cell textAlign="right" color="bad">
                  {format(row.taken)}
                </Table.Cell>
                <Table.Cell textAlign="right" color="good">
                  {format(row.healed)}
                </Table.Cell>
                <Table.Cell textAlign="right">
                  {signed(row.taken - row.healed)}
                </Table.Cell>
              </Table.Row>
            ))}
          </Table>
        )}
      </Section>
      <Section title="By cause">
        {causes.length === 0 ? (
          <NoticeBox info>Nothing has changed yet.</NoticeBox>
        ) : (
          <Table>
            <Table.Row header>
              <Table.Cell>Who · how</Table.Cell>
              <Table.Cell textAlign="right">Changes</Table.Cell>
              <Table.Cell textAlign="right">Taken</Table.Cell>
              <Table.Cell textAlign="right">Healed</Table.Cell>
            </Table.Row>
            {causes.map((cause) => (
              <Table.Row key={cause.name} className="candystripe">
                <Table.Cell>{cause.name}</Table.Cell>
                <Table.Cell textAlign="right">{cause.changes}</Table.Cell>
                <Table.Cell textAlign="right" color="bad">
                  {format(cause.taken)}
                </Table.Cell>
                <Table.Cell textAlign="right" color="good">
                  {format(cause.healed)}
                </Table.Cell>
              </Table.Row>
            ))}
          </Table>
        )}
      </Section>
    </Section>
  );
};

const ChangeLog = (props) => {
  const { data } = useBackend<Data>();
  const colors = Object.fromEntries(
    data.damage.map((row) => [row.type, row.color]),
  );
  const names = Object.fromEntries(
    data.damage.map((row) => [row.type, row.name]),
  );
  const hidden = data.change_count - data.entries.length;

  return (
    <Section fill scrollable>
      {hidden > 0 && (
        <NoticeBox>
          Showing the latest {data.entries.length} changes; {hidden} older
          changes were dropped.
        </NoticeBox>
      )}
      {data.entries.length === 0 ? (
        <NoticeBox info>Nothing has changed yet.</NoticeBox>
      ) : (
        <Table>
          <Table.Row header>
            <Table.Cell collapsing>Time</Table.Cell>
            <Table.Cell collapsing textAlign="right">
              Change
            </Table.Cell>
            <Table.Cell collapsing>Type</Table.Cell>
            <Table.Cell>Part</Table.Cell>
            <Table.Cell collapsing textAlign="right">
              Health
            </Table.Cell>
            <Table.Cell>Cause</Table.Cell>
            <Table.Cell>By</Table.Cell>
          </Table.Row>
          {data.entries
            .map((entry, index) => (
              <Table.Row key={index} className="candystripe">
                <Table.Cell collapsing color="label">
                  {entry.time}
                </Table.Cell>
                <Table.Cell
                  collapsing
                  textAlign="right"
                  bold
                  color={entry.delta > 0 ? 'bad' : 'good'}
                >
                  {entry.delta > 0 ? '▼' : '▲'} {signed(-entry.delta)}
                </Table.Cell>
                <Table.Cell collapsing color={colors[entry.type]}>
                  {names[entry.type] ?? entry.type}
                </Table.Cell>
                <Table.Cell>
                  {entry.part ?? '-'}
                  {entry.part_status && (
                    <Box inline color="label" ml={1}>
                      {entry.part_status}
                    </Box>
                  )}
                </Table.Cell>
                <Table.Cell collapsing textAlign="right">
                  {format(entry.health)}
                </Table.Cell>
                <Table.Cell>
                  <Box bold>{entry.proc ?? 'unknown'}</Box>
                  {entry.cause && (
                    <Box fontSize="0.9em" color="label">
                      {entry.cause} ({entry.cause_type})
                    </Box>
                  )}
                </Table.Cell>
                <Table.Cell>{entry.user ?? '-'}</Table.Cell>
              </Table.Row>
            ))
            .reverse()}
        </Table>
      )}
    </Section>
  );
};
