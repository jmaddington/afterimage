//! SQLite index: metadata, FTS5 text search, embeddings, retention.

use crate::detect::{Rect, SecretKind};
use rusqlite::{Connection, OptionalExtension, Row, params, params_from_iter, types::Value};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub type Res<T> = rusqlite::Result<T>;

#[derive(Debug, Clone, Serialize, Deserialize, uniffi::Record)]
pub struct AppRef {
    pub name: String,
    pub bundle_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, uniffi::Record)]
pub struct Region {
    pub kind: String,
    pub rect: Rect,
    /// What hid it, e.g. "card" or "model,label". Empty on pictures from before this was kept.
    #[serde(default)]
    pub why: String,
}

/// One line of the developer log. Text is redacted before it gets here.
#[derive(Debug, Clone, Default, uniffi::Record)]
pub struct DevEntry {
    pub id: i64,
    /// Milliseconds since 1970.
    pub at: i64,
    pub shot_id: Option<i64>,
    /// "check", "describe", "embed", "load", "unload", "capture".
    pub kind: String,
    pub model: String,
    pub ms: u64,
    pub ok: bool,
    pub note: String,
    pub request: String,
    pub response: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, uniffi::Record)]
pub struct IndexedLine {
    pub text: String,
    pub rect: Rect,
}

/// Everything recorded about the moment of capture.
// AIDEV-NOTE: stored as JSON in shots.moment; a field added later needs #[serde(default)] or every older row reads as blank.
#[derive(Debug, Clone, Default, Serialize, Deserialize, uniffi::Record)]
pub struct Moment {
    pub taken_at: i64,
    pub trigger: String,
    pub display: String,
    pub app_name: String,
    pub bundle_id: String,
    pub window_title: String,
    pub url: String,
    pub user_name: String,
    pub full_name: String,
    pub host: String,
    pub sessions: Vec<String>,
    pub running_apps: Vec<AppRef>,
    /// Which window this is a picture of: the same for as long as the window lives and Afterimage runs. Empty for a
    /// picture of a whole display, and for every picture from before windows were photographed on their own.
    #[serde(default)]
    #[uniffi(default = "")]
    pub window_key: String,
    /// That window was the one in front. False for a window photographed in the background.
    #[serde(default)]
    #[uniffi(default = false)]
    pub window_front: bool,
    /// Seconds since a key or the pointer was last touched when this was taken. 0 on pictures from before it was kept.
    #[serde(default)]
    #[uniffi(default = 0)]
    pub idle_secs: u32,
}

impl Moment {
    /// A window nobody was looking at: photographed because it changed, not because the person was in it.
    pub fn background_window(&self) -> bool {
        !self.window_key.is_empty() && !self.window_front
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Shot {
    pub id: i64,
    pub moment: Moment,
    pub path: String,
    pub thumb_path: String,
    pub width: u32,
    pub height: u32,
    pub bytes: u64,
    pub regions: Vec<Region>,
    pub description: String,
    pub tags: Vec<String>,
    pub kept: bool,
    pub indexed: bool,
    /// Whether the language model checked this shot, or only the built-in rules did.
    pub ai_checked: bool,
    /// The model that checked this picture for secrets. Empty when only the rules did, or it was saved before this was kept.
    #[uniffi(default = "")]
    pub check_model: String,
    /// The model that wrote the description. Empty when there is none yet, or it was written before this was kept.
    #[uniffi(default = "")]
    pub describe_model: String,
    /// The fuller account kept beside the description, when both were asked for. Empty otherwise.
    #[uniffi(default = "")]
    pub detail: String,
    /// The model that wrote the fuller account in the idle pass. Empty: there was none, or the describing model wrote it.
    #[uniffi(default = "")]
    pub detail_model: String,
}

/// How long one step took, in developer mode. Numbers and names only: never anything that was on the screen.
// AIDEV-NOTE: privacy-critical. No title, no text, no picture id. Removed by Forget, and with developer mode.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Timing {
    /// Milliseconds since 1970, when the step ended.
    pub at: i64,
    /// "check", "save", "describe", "describe-full", "embed", "second-pass", "seal", "open", "waited".
    pub op: String,
    pub ms: u64,
    pub ok: bool,
    /// The model asked. Empty for steps that ask none.
    pub model: String,
    /// Where LM Studio is, as host:port. Empty for steps that ask no model.
    pub host: String,
    /// The thinking level wanted.
    pub effort: String,
    /// Width times height of the screenshot.
    pub pixels: u64,
    /// Lines of text in it.
    pub lines: u32,
    /// Requests the step made.
    pub requests: u32,
    /// How many requests the model answered at once at the time.
    pub slots: u32,
}

/// Steps of one kind, done with the same model, host, thinking level and size of screenshot.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct TimingGroup {
    pub op: String,
    pub model: String,
    pub host: String,
    pub effort: String,
    /// "under 2 MP", "2 to 6 MP", "6 to 12 MP", "over 12 MP".
    pub size: String,
    pub count: u64,
    pub failed: u64,
    pub median_ms: u64,
    pub p90_ms: u64,
    pub max_ms: u64,
}

fn size_of(pixels: u64) -> &'static str {
    match pixels {
        0..2_000_000 => "under 2 MP",
        2_000_000..6_000_000 => "2 to 6 MP",
        6_000_000..12_000_000 => "6 to 12 MP",
        _ => "over 12 MP",
    }
}

#[derive(Debug, Clone, Default, uniffi::Record)]
pub struct Filter {
    pub text: String,
    pub bundle_id: Option<String>,
    pub from: Option<i64>,
    pub to: Option<i64>,
    pub only_kept: bool,
    pub only_hidden: bool,
    /// Only pictures of this display, by the name it had.
    #[uniffi(default = None)]
    pub display: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct AppCount {
    pub name: String,
    pub bundle_id: String,
    pub count: u64,
}

#[derive(Debug, Clone, Default, uniffi::Record)]
pub struct Stats {
    pub count: u64,
    pub bytes: u64,
    pub kept: u64,
    pub hidden: u64,
    pub pending: u64,
    /// Pictures whose search-by-meaning data was made by a different model and is being remade.
    #[uniffi(default = 0)]
    pub reindexing: u64,
    pub oldest: Option<i64>,
    /// Pictures the model failed to describe three times; they wait for "Describe Again".
    #[uniffi(default = 0)]
    pub given_up: u64,
}

pub struct NewShot {
    pub moment: Moment,
    pub path: String,
    pub thumb_path: String,
    pub width: u32,
    pub height: u32,
    pub bytes: u64,
    pub regions: Vec<Region>,
    pub lines: Vec<IndexedLine>,
    pub ai_checked: bool,
    /// The model that checked it, or empty.
    pub check_model: String,
}

/// A question as a vector, with the model that made it and how to read its scores.
pub struct Near<'a> {
    pub vector: &'a [f32],
    pub model: &'a str,
    pub floor: f32,
    pub band: f32,
}

use crate::activity::ActivitySpan;

pub struct Store {
    db: Connection,
    pub root: PathBuf,
}

const COLS: &str = "s.id,s.moment,s.path,s.thumb,s.width,s.height,s.bytes,s.regions,s.description,s.tags,s.kept,s.indexed,s.ai_checked,s.check_model,s.describe_model,s.detail,s.detail_model";

// AIDEV-NOTE: where a column selected right after COLS lands; keep in step with COLS.
const LINES_COL: usize = 17;

fn row_to_shot(root: &Path, r: &Row) -> Res<Shot> {
    let js = |i: usize| -> Res<String> { r.get(i) };
    let abs = |p: String| root.join(p).to_string_lossy().into_owned();
    Ok(Shot {
        id: r.get(0)?,
        moment: serde_json::from_str(&js(1)?).unwrap_or_default(),
        path: abs(r.get(2)?),
        thumb_path: abs(r.get(3)?),
        width: r.get(4)?,
        height: r.get(5)?,
        bytes: r.get::<_, i64>(6)? as u64,
        regions: serde_json::from_str(&js(7)?).unwrap_or_default(),
        description: r.get(8)?,
        tags: serde_json::from_str(&js(9)?).unwrap_or_default(),
        kept: r.get(10)?,
        indexed: r.get::<_, i64>(11)? == 1,
        ai_checked: r.get(12)?,
        check_model: r.get::<_, Option<String>>(13)?.unwrap_or_default(),
        describe_model: r.get::<_, Option<String>>(14)?.unwrap_or_default(),
        detail: r.get::<_, Option<String>>(15)?.unwrap_or_default(),
        detail_model: r.get::<_, Option<String>>(16)?.unwrap_or_default(),
    })
}

/// Quote user text into a safe FTS5 query: every word must match, the last as a prefix.
/// "Quoted phrases" stay phrases; -word excludes.
pub fn fts_query(text: &str) -> Option<String> {
    let mut pos = Vec::new();
    let mut neg = Vec::new();
    for (i, part) in text.split('"').enumerate() {
        if i % 2 == 1 {
            let p = part.trim();
            if p.chars().any(char::is_alphanumeric) {
                pos.push((p.to_owned(), false));
            }
        } else {
            for w in part.split_whitespace() {
                let (n, w) = match w.strip_prefix('-') {
                    Some(x) => (true, x),
                    None => (false, w),
                };
                if w.chars().any(char::is_alphanumeric) {
                    if n { neg.push(w.to_owned()) } else { pos.push((w.to_owned(), true)) }
                }
            }
        }
    }
    if pos.is_empty() {
        return None;
    }
    let mut q = pos.iter().map(|(w, pre)| format!("\"{w}\"{}", if *pre { "*" } else { "" })).collect::<Vec<_>>().join(" AND ");
    for n in neg {
        q = format!("({q}) NOT \"{n}\"");
    }
    Some(q)
}

impl Store {
    pub fn open(root: &Path) -> Res<Self> {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::create_dir_all(root.join("Shots"));
        let _ = std::fs::set_permissions(root, std::fs::Permissions::from_mode(0o700));
        let _ = std::fs::write(root.join(".metadata_never_index"), "");
        let db = Connection::open(root.join("index.sqlite"))?;
        let version: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        // AIDEV-NOTE: secure_delete + FTS secure-delete: a deleted shot's text must not linger in free pages.
        db.execute_batch(
            "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON; PRAGMA busy_timeout=5000; PRAGMA foreign_keys=ON;
             CREATE TABLE IF NOT EXISTS shots(
               id INTEGER PRIMARY KEY AUTOINCREMENT, taken_at INTEGER NOT NULL, bundle_id TEXT NOT NULL, app_name TEXT NOT NULL,
               moment TEXT NOT NULL, path TEXT NOT NULL, thumb TEXT NOT NULL, width INTEGER, height INTEGER, bytes INTEGER,
               regions TEXT NOT NULL, hidden INTEGER NOT NULL, lines TEXT NOT NULL, description TEXT NOT NULL DEFAULT '',
               tags TEXT NOT NULL DEFAULT '[]', kept INTEGER NOT NULL DEFAULT 0, indexed INTEGER NOT NULL DEFAULT 0,
               attempts INTEGER NOT NULL DEFAULT 0, ai_checked INTEGER NOT NULL, embedding BLOB);
             CREATE INDEX IF NOT EXISTS shots_time ON shots(taken_at);
             CREATE INDEX IF NOT EXISTS shots_app ON shots(bundle_id, taken_at);
             CREATE INDEX IF NOT EXISTS shots_todo ON shots(id) WHERE indexed=0;
             CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(title, description, body, app, tokenize='unicode61 remove_diacritics 2');
             CREATE TABLE IF NOT EXISTS dev(
               id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, shot_id INTEGER REFERENCES shots(id) ON DELETE CASCADE,
               kind TEXT NOT NULL, model TEXT NOT NULL, ms INTEGER NOT NULL, ok INTEGER NOT NULL, note TEXT NOT NULL,
               request TEXT NOT NULL, response TEXT NOT NULL);
             CREATE INDEX IF NOT EXISTS dev_shot ON dev(shot_id);
             CREATE TABLE IF NOT EXISTS timings(
               id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, op TEXT NOT NULL, ms INTEGER NOT NULL, ok INTEGER NOT NULL,
               model TEXT NOT NULL, host TEXT NOT NULL, effort TEXT NOT NULL, pixels INTEGER NOT NULL, lines INTEGER NOT NULL,
               requests INTEGER NOT NULL, slots INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS activity(
               id INTEGER PRIMARY KEY AUTOINCREMENT, start INTEGER NOT NULL, end INTEGER NOT NULL, app TEXT NOT NULL, bundle_id TEXT NOT NULL,
               title TEXT NOT NULL, url TEXT NOT NULL, private_time INTEGER NOT NULL, others TEXT NOT NULL);
             CREATE INDEX IF NOT EXISTS activity_time ON activity(start);
             INSERT INTO fts(fts, rank) VALUES('secure-delete', 1);",
        )?;
        // Added after the first release: which model made each picture's vector.
        let has: bool = db.query_row("SELECT COUNT(*) FROM pragma_table_info('shots') WHERE name='embed_model'", [], |r| r.get::<_, i64>(0))? > 0;
        if !has {
            db.execute_batch("ALTER TABLE shots ADD COLUMN embed_model TEXT;")?;
        }
        // AIDEV-NOTE: added in 0.1.6: which model checked each picture and which described it. NULL on older rows.
        // AIDEV-NOTE: `detail` added in 0.1.10: the fuller account beside the description. NULL on older rows.
        // AIDEV-NOTE: `deep` (0.1.12): the idle pass. NULL/0 not yet, 1 done, 2 given up. `detail_model`: who wrote it.
        for col in ["check_model", "describe_model", "detail", "detail_model", "deep"] {
            let has: bool = db.query_row("SELECT COUNT(*) FROM pragma_table_info('shots') WHERE name=?", [col], |r| r.get::<_, i64>(0))? > 0;
            if !has {
                db.execute_batch(&format!("ALTER TABLE shots ADD COLUMN {col} TEXT;"))?;
            }
        }
        // AIDEV-NOTE: user_version 2 (0.1.26): a vector the describe pass failed to make was stamped with the model's name,
        // AIDEV-NOTE: so it was never made again (afterimage-adi). Unstamped once, the re-embed pass makes them.
        if version < 2 {
            let has: bool = db.query_row("SELECT COUNT(*) FROM pragma_table_info('shots') WHERE name='embed_model'", [], |r| r.get::<_, i64>(0))? > 0;
            if has {
                db.execute("UPDATE shots SET embed_model='' WHERE indexed=1 AND embedding IS NULL AND COALESCE(embed_model,'')!=''", [])?;
            }
            db.execute_batch("PRAGMA user_version=2;")?;
        }
        // AIDEV-NOTE: `activity.call` (0.1.21): a microphone or camera was in use. `activity.url` holds the site's host only.
        let has: bool = db.query_row("SELECT COUNT(*) FROM pragma_table_info('activity') WHERE name='call'", [], |r| r.get::<_, i64>(0))? > 0;
        if !has {
            db.execute_batch("ALTER TABLE activity ADD COLUMN call INTEGER NOT NULL DEFAULT 0;")?;
        }
        let _ = std::fs::set_permissions(root.join("index.sqlite"), std::fs::Permissions::from_mode(0o600));
        Ok(Self { db, root: root.to_owned() })
    }

    pub fn insert(&mut self, n: &NewShot) -> Res<i64> {
        let j = |v: &dyn erased::Ser| v.json();
        let tx = self.db.transaction()?;
        tx.execute(
            "INSERT INTO shots(taken_at,bundle_id,app_name,moment,path,thumb,width,height,bytes,regions,hidden,lines,ai_checked,check_model) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            params![n.moment.taken_at, n.moment.bundle_id, n.moment.app_name, j(&n.moment), n.path, n.thumb_path, n.width, n.height,
                    n.bytes as i64, j(&n.regions), n.regions.len() as i64, j(&n.lines), n.ai_checked, n.check_model],
        )?;
        let id = tx.last_insert_rowid();
        let body = n.lines.iter().map(|l| l.text.as_str()).collect::<Vec<_>>().join("\n");
        tx.execute("INSERT INTO fts(rowid,title,description,body,app) VALUES(?,?,?,?,?)",
            params![id, format!("{} {}", n.moment.window_title, n.moment.url), "", body, n.moment.app_name])?;
        tx.commit()?;
        Ok(id)
    }

    /// Next shot awaiting a description: (shot, text body). `taken`: ones somebody is already describing.
    // AIDEV-NOTE: oldest taken first, here and in next_shallow/next_stale (owner's choice, 2026-12-01). Not by id: a
    // AIDEV-NOTE: picture that waited for the model gets its row late.
    pub fn next_pending(&self, taken: &[i64]) -> Res<Option<(Shot, String)>> {
        let not = taken.iter().map(|i| i.to_string()).collect::<Vec<_>>().join(",");
        self.db
            .query_row(&format!("SELECT {COLS}, s.lines FROM shots s WHERE indexed=0 AND attempts<3 AND id NOT IN ({not}) ORDER BY taken_at, id LIMIT 1"), [], |r| {
                let lines: Vec<IndexedLine> = serde_json::from_str(&r.get::<_, String>(LINES_COL)?).unwrap_or_default();
                Ok((row_to_shot(&self.root, r)?, lines.into_iter().map(|l| l.text).collect::<Vec<_>>().join("\n")))
            })
            .optional()
    }

    pub fn bump_attempts(&self, id: i64) -> Res<()> {
        self.db.execute("UPDATE shots SET attempts=attempts+1 WHERE id=?", [id]).map(|_| ())
    }

    /// Put undescribed pictures back in the queue with their tries cleared. `ids` empty: every one that was given up on.
    /// Returns how many.
    pub fn describe_again(&self, ids: &[i64]) -> Res<u64> {
        let n = if ids.is_empty() {
            self.db.execute("UPDATE shots SET attempts=0 WHERE indexed=0 AND attempts>0", [])?
        } else {
            let list = ids.iter().map(|i| i.to_string()).collect::<Vec<_>>().join(",");
            self.db.execute(&format!("UPDATE shots SET attempts=0 WHERE indexed=0 AND attempts>0 AND id IN ({list})"), [])?
        };
        Ok(n as u64)
    }

    fn blob(emb: Option<&[f32]>) -> Option<Vec<u8>> {
        emb.map(|e| e.iter().map(|x| (x * 127.0).round().clamp(-127.0, 127.0) as i8 as u8).collect())
    }

    /// `model`: the embedding model that made `emb`, or that was tried. `by`: the model that wrote the description.
    /// The short description of a picture still waiting for its fuller one: kept so it needn't be written twice.
    pub fn keep_brief(&mut self, id: i64, description: &str, tags: &[String]) -> Res<()> {
        self.db.execute("UPDATE shots SET description=?,tags=? WHERE id=? AND indexed=0", params![description, serde_json::to_string(tags).unwrap_or_default(), id])?;
        Ok(())
    }

    /// The oldest described picture the idle pass hasn't been over: (shot, text body).
    pub fn next_shallow(&self) -> Res<Option<(Shot, String)>> {
        self.db
            .query_row(&format!("SELECT {COLS},s.lines FROM shots s WHERE indexed=1 AND COALESCE(deep,0)=0 ORDER BY taken_at, id LIMIT 1"), [], |r| {
                let lines: Vec<IndexedLine> = serde_json::from_str(&r.get::<_, String>(LINES_COL)?).unwrap_or_default();
                Ok((row_to_shot(&self.root, r)?, lines.iter().map(|l| l.text.as_str()).collect::<Vec<_>>().join("\n")))
            })
            .optional()
    }

    /// The idle pass is done with a picture: its fuller account and who wrote it. `None`: it couldn't, and won't try again.
    pub fn finish_deep(&mut self, id: i64, detail: Option<(&str, &str)>) -> Res<()> {
        let tx = self.db.transaction()?;
        match detail {
            Some((text, by)) => {
                tx.execute("UPDATE shots SET detail=?,detail_model=?,deep=1 WHERE id=?", params![text, by, id])?;
                let (d, tags): (String, String) = tx.query_row("SELECT description,tags FROM shots WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?)))?;
                let tags: Vec<String> = serde_json::from_str(&tags).unwrap_or_default();
                tx.execute("UPDATE fts SET description=? WHERE rowid=?", params![format!("{d} {text} {}", tags.join(" ")), id])?;
            }
            None => {
                tx.execute("UPDATE shots SET deep=2 WHERE id=?", [id])?;
            }
        }
        tx.commit()
    }

    /// `detail`: the fuller account kept beside the description, or empty. Searched with it.
    #[allow(clippy::too_many_arguments)]
    pub fn finish_index(&mut self, id: i64, description: &str, detail: &str, tags: &[String], emb: Option<&[f32]>, model: &str, by: &str) -> Res<bool> {
        let tx = self.db.transaction()?;
        let n = tx.execute("UPDATE shots SET description=?,detail=?,tags=?,embedding=?,embed_model=?,describe_model=?,indexed=1 WHERE id=?",
            params![description, detail, serde_json::to_string(tags).unwrap_or_default(), Self::blob(emb), model, by, id])?;
        if n == 1 {
            tx.execute("UPDATE fts SET description=? WHERE rowid=?", params![format!("{description} {detail} {}", tags.join(" ")), id])?;
        }
        tx.commit()?;
        Ok(n == 1)
    }

    const STALE: &'static str = "indexed=1 AND COALESCE(embed_model, ?1) != ?2";

    /// A described picture whose vector another model made: (shot, text body).
    /// `not`: pictures passed over for now.
    pub fn next_stale(&self, model: &str, not: &[i64]) -> Res<Option<(Shot, String)>> {
        let not = not.iter().map(|i| i.to_string()).collect::<Vec<_>>().join(",");
        self.db
            .query_row(&format!("SELECT {COLS}, s.lines FROM shots s WHERE {} AND s.id NOT IN ({not}) ORDER BY taken_at, id LIMIT 1", Self::STALE), [crate::lm::FIRST_EMBED_MODEL, model], |r| {
                let lines: Vec<IndexedLine> = serde_json::from_str(&r.get::<_, String>(LINES_COL)?).unwrap_or_default();
                Ok((row_to_shot(&self.root, r)?, lines.into_iter().map(|l| l.text).collect::<Vec<_>>().join("\n")))
            })
            .optional()
    }
    pub fn stale_count(&self, model: &str) -> Res<u64> {
        self.db.query_row(&format!("SELECT COUNT(*) FROM shots WHERE {}", Self::STALE), [crate::lm::FIRST_EMBED_MODEL, model], |r| r.get::<_, i64>(0)).map(|n| n as u64)
    }
    /// None records that this model was tried and had nothing to give, so the picture isn't tried forever.
    pub fn set_embedding(&self, id: i64, emb: Option<&[f32]>, model: &str) -> Res<()> {
        self.db.execute("UPDATE shots SET embedding=?,embed_model=? WHERE id=?", params![Self::blob(emb), model, id]).map(|_| ())
    }

    fn clauses(f: &Filter) -> (String, Vec<Value>) {
        let mut sql = String::from("1");
        let mut a = Vec::new();
        if let Some(b) = &f.bundle_id {
            sql += " AND s.bundle_id=?";
            a.push(Value::Text(b.clone()));
        }
        if let Some(d) = &f.display {
            sql += " AND json_extract(s.moment,'$.display')=?";
            a.push(Value::Text(d.clone()));
        }
        if let Some(t) = f.from {
            sql += " AND s.taken_at>=?";
            a.push(Value::Integer(t));
        }
        if let Some(t) = f.to {
            sql += " AND s.taken_at<?";
            a.push(Value::Integer(t));
        }
        if f.only_kept {
            sql += " AND s.kept=1";
        }
        if f.only_hidden {
            sql += " AND s.hidden>0";
        }
        (sql, a)
    }

    pub fn list(&self, f: &Filter, limit: u32, offset: u32) -> Res<Vec<Shot>> {
        let (w, mut a) = Self::clauses(f);
        a.push(Value::Integer(limit as i64));
        a.push(Value::Integer(offset as i64));
        let mut st = self.db.prepare(&format!("SELECT {COLS} FROM shots s WHERE {w} ORDER BY taken_at DESC, id DESC LIMIT ? OFFSET ?"))?;
        st.query_map(params_from_iter(a), |r| row_to_shot(&self.root, r))?.collect()
    }

    /// Keyword hits, best first, optionally fused with nearest neighbours of `emb` (reciprocal rank fusion).
    pub fn search(&self, f: &Filter, near: Option<&Near>, limit: u32) -> Res<Vec<Shot>> {
        let (w, a) = Self::clauses(f);
        let mut score: std::collections::HashMap<i64, f64> = Default::default();
        if let Some(q) = fts_query(&f.text) {
            let mut args = vec![Value::Text(q)];
            args.extend(a.iter().cloned());
            args.push(Value::Integer(limit as i64));
            let mut st = self.db.prepare(&format!("SELECT s.id FROM fts JOIN shots s ON s.id=fts.rowid WHERE fts MATCH ? AND {w} ORDER BY bm25(fts,6.0,4.0,1.0,3.0), s.taken_at DESC LIMIT ?"))?;
            let ids: Vec<i64> = st.query_map(params_from_iter(args), |r| r.get(0))?.collect::<Res<_>>()?;
            for (i, id) in ids.iter().enumerate() {
                *score.entry(*id).or_default() += 1.4 / (30.0 + i as f64);
            }
        }
        if let Some(n) = near {
            let e = n.vector;
            // Only vectors the same model made can be compared with the question.
            let mut args = a.clone();
            args.push(Value::Text(crate::lm::FIRST_EMBED_MODEL.into()));
            args.push(Value::Text(n.model.into()));
            let mut st = self.db.prepare(&format!("SELECT s.id, s.embedding FROM shots s WHERE s.embedding IS NOT NULL AND {w} AND COALESCE(s.embed_model, ?) = ?"))?;
            let mut found: Vec<(f32, i64)> = st
                .query_map(params_from_iter(args), |r| {
                    let b = r.get_ref(1)?.as_blob().unwrap_or(&[]);
                    let d: f32 = if b.len() == e.len() { b.iter().zip(e).map(|(x, y)| *x as i8 as f32 * y).sum::<f32>() / 127.0 } else { -1.0 };
                    Ok((d, r.get::<_, i64>(0)?))
                })?
                .collect::<Res<_>>()?;
            found.sort_by(|x, y| y.0.total_cmp(&x.0));
            let best = found.first().map_or(0.0, |n| n.0);
            // Unrelated text still scores something; only a tight band under the best, above the model's floor, means anything.
            for (i, (d, id)) in found.iter().take(40).enumerate() {
                if *d >= n.floor && *d >= best - n.band && *d > 0.0 {
                    *score.entry(*id).or_default() += 1.0 / (30.0 + i as f64);
                }
            }
        }
        let mut ids: Vec<(i64, f64)> = score.into_iter().collect();
        ids.sort_by(|a, b| b.1.total_cmp(&a.1).then(b.0.cmp(&a.0)));
        ids.truncate(limit as usize);
        let mut st = self.db.prepare(&format!("SELECT {COLS} FROM shots s WHERE s.id=?"))?;
        ids.iter().map(|(id, _)| st.query_row([id], |r| row_to_shot(&self.root, r))).collect()
    }

    pub fn lines(&self, id: i64) -> Res<Vec<IndexedLine>> {
        let j: Option<String> = self.db.query_row("SELECT lines FROM shots WHERE id=?", [id], |r| r.get(0)).optional()?;
        Ok(j.and_then(|j| serde_json::from_str(&j).ok()).unwrap_or_default())
    }

    pub fn apps(&self) -> Res<Vec<AppCount>> {
        let mut st = self.db.prepare("SELECT MAX(app_name),bundle_id,COUNT(*) FROM shots WHERE bundle_id<>'' GROUP BY bundle_id ORDER BY 3 DESC")?;
        st.query_map([], |r| Ok(AppCount { name: r.get(0)?, bundle_id: r.get(1)?, count: r.get::<_, i64>(2)? as u64 }))?.collect()
    }

    /// The displays pictures were taken of, most pictures first. Counted like apps, with the name in `name`.
    pub fn displays(&self) -> Res<Vec<AppCount>> {
        let mut st = self.db.prepare("SELECT json_extract(moment,'$.display') AS d,COUNT(*) FROM shots WHERE d<>'' GROUP BY d ORDER BY 2 DESC, d")?;
        st.query_map([], |r| Ok(AppCount { name: r.get(0)?, bundle_id: String::new(), count: r.get::<_, i64>(1)? as u64 }))?.collect()
    }

    pub fn stats(&self) -> Res<Stats> {
        self.db.query_row(
            "SELECT COUNT(*),COALESCE(SUM(bytes),0),COALESCE(SUM(kept),0),COALESCE(SUM(hidden>0),0),COALESCE(SUM(indexed=0 AND attempts<3),0),MIN(taken_at),COALESCE(SUM(indexed=0 AND attempts>=3),0) FROM shots",
            [],
            |r| {
                let g = |i: usize| -> Res<u64> { Ok(r.get::<_, i64>(i)? as u64) };
                Ok(Stats { count: g(0)?, bytes: g(1)?, kept: g(2)?, hidden: g(3)?, pending: g(4)?, reindexing: 0, oldest: r.get(5)?, given_up: g(6)? })
            },
        )
    }

    pub fn set_kept(&self, ids: &[i64], kept: bool) -> Res<()> {
        for id in ids {
            self.db.execute("UPDATE shots SET kept=? WHERE id=?", params![kept, id])?;
        }
        Ok(())
    }

    pub fn get(&self, id: i64) -> Res<Option<Shot>> {
        self.db.query_row(&format!("SELECT {COLS} FROM shots s WHERE s.id=?"), [id], |r| row_to_shot(&self.root, r)).optional()
    }

    pub fn ids_matching(&self, f: &Filter) -> Res<Vec<i64>> {
        let (w, a) = Self::clauses(f);
        let mut st = self.db.prepare(&format!("SELECT s.id FROM shots s WHERE {w}"))?;
        st.query_map(params_from_iter(a), |r| r.get(0))?.collect()
    }

    /// Remove rows and files. Returns how many shots were removed and how many files could not be.
    pub fn delete(&mut self, ids: &[i64]) -> Res<(u64, u64)> {
        let mut files = Vec::new();
        let tx = self.db.transaction()?;
        let mut n = 0;
        for id in ids {
            let f: Option<(String, String)> = tx.query_row("SELECT path,thumb FROM shots WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?))).optional()?;
            if let Some((p, t)) = f {
                tx.execute("DELETE FROM fts WHERE rowid=?", [id])?;
                tx.execute("DELETE FROM shots WHERE id=?", [id])?;
                files.push(p);
                files.push(t);
                n += 1;
            }
        }
        tx.commit()?;
        let mut failed = 0;
        for f in &files {
            if let Err(e) = std::fs::remove_file(self.root.join(f)) {
                if e.kind() != std::io::ErrorKind::NotFound {
                    failed += 1;
                    log::error!("could not delete a shot file: {e} [AIMG-DELFILE]");
                }
            }
        }
        if n > 0 {
            let _ = self.db.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()));
        }
        Ok((n, failed))
    }

    pub fn activity_open(&self, a: &ActivitySpan) -> Res<i64> {
        self.db.execute("INSERT INTO activity(start,end,app,bundle_id,title,url,private_time,others,call) VALUES(?,?,?,?,?,?,?,?,?)",
            params![a.start, a.end, a.app, a.bundle_id, a.title, a.url, a.private_time, serde_json::to_string(&a.others).unwrap_or_default(), a.call])?;
        Ok(self.db.last_insert_rowid())
    }
    pub fn activity_extend(&self, id: i64, end: i64) -> Res<()> {
        self.db.execute("UPDATE activity SET end=? WHERE id=? AND end<?", params![end, id, end]).map(|_| ())
    }
    pub fn activity_retitle(&self, id: i64, title: &str) -> Res<()> {
        self.db.execute("UPDATE activity SET title=? WHERE id=?", params![title, id]).map(|_| ())
    }
    /// Stretches that overlap the range, oldest first.
    pub fn activity_list(&self, from: i64, to: i64, limit: u32) -> Res<Vec<ActivitySpan>> {
        let mut st = self.db.prepare("SELECT id,start,end,app,bundle_id,title,url,private_time,others,call FROM activity WHERE start<? AND end>=? ORDER BY start LIMIT ?")?;
        st.query_map(params![to, from, limit], |r| {
            Ok(ActivitySpan { id: r.get(0)?, start: r.get(1)?, end: r.get(2)?, app: r.get(3)?, bundle_id: r.get(4)?, title: r.get(5)?, url: r.get(6)?, private_time: r.get(7)?,
                              others: serde_json::from_str(&r.get::<_, String>(8)?).unwrap_or_default(), call: r.get(9)? })
        })?
        .collect()
    }
    /// The picture taken nearest a moment, within `within` ms: one of the screen or of the window in front.
    pub fn shot_near(&self, at: i64, within: i64) -> Res<Option<Shot>> {
        self.db
            .query_row(
                &format!("SELECT {COLS} FROM shots s WHERE taken_at BETWEEN ? AND ? AND (COALESCE(json_extract(moment,'$.window_key'),'')='' OR json_extract(moment,'$.window_front')) ORDER BY ABS(taken_at-?) LIMIT 1"),
                params![at - within, at + within, at],
                |r| row_to_shot(&self.root, r),
            )
            .optional()
    }

    /// Forget a span of time: every stretch that touches it goes whole. A stretch can't be cut, because its title may
    /// have been learnt during the part being forgotten.
    pub fn activity_forget(&self, from: i64, to: i64) -> Res<()> {
        self.db.execute("DELETE FROM activity WHERE start<? AND end>=?", [to, from])?;
        let _ = self.db.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()));
        Ok(())
    }
    pub fn activity_expire(&self, before: i64) -> Res<()> {
        self.db.execute("DELETE FROM activity WHERE end<?", [before]).map(|_| ())
    }

    pub fn dev_add(&self, e: &DevEntry) -> Res<()> {
        self.db
            .execute("INSERT INTO dev(at,shot_id,kind,model,ms,ok,note,request,response) VALUES(?,?,?,?,?,?,?,?,?)",
                params![e.at, e.shot_id, e.kind, e.model, e.ms as i64, e.ok, e.note, e.request, e.response])
            .map(|_| ())
    }

    /// Newest first; `before` is the last id of the previous page.
    pub fn dev_list(&self, limit: u32, before: Option<i64>) -> Res<Vec<DevEntry>> {
        let mut st = self.db.prepare("SELECT id,at,shot_id,kind,model,ms,ok,note,request,response FROM dev WHERE id<? ORDER BY id DESC LIMIT ?")?;
        st.query_map(params![before.unwrap_or(i64::MAX), limit], |r| {
            Ok(DevEntry { id: r.get(0)?, at: r.get(1)?, shot_id: r.get(2)?, kind: r.get(3)?, model: r.get(4)?, ms: r.get::<_, i64>(5)? as u64,
                          ok: r.get(6)?, note: r.get(7)?, request: r.get(8)?, response: r.get(9)? })
        })?
        .collect()
    }

    fn dev_delete(&self, sql: &str, p: impl rusqlite::Params) -> Res<()> {
        if self.db.execute(sql, p)? > 0 {
            let _ = self.db.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()));
        }
        Ok(())
    }
    pub fn timing_add(&self, rows: &[Timing]) -> Res<()> {
        let mut st = self.db.prepare("INSERT INTO timings(at,op,ms,ok,model,host,effort,pixels,lines,requests,slots) VALUES(?,?,?,?,?,?,?,?,?,?,?)")?;
        for t in rows {
            st.execute(params![t.at, t.op, t.ms as i64, t.ok, t.model, t.host, t.effort, t.pixels as i64, t.lines, t.requests, t.slots])?;
        }
        Ok(())
    }
    /// Newest first.
    pub fn timing_list(&self, limit: u32) -> Res<Vec<Timing>> {
        let mut st = self.db.prepare("SELECT at,op,ms,ok,model,host,effort,pixels,lines,requests,slots FROM timings ORDER BY id DESC LIMIT ?")?;
        st.query_map([limit], |r| {
            Ok(Timing { at: r.get(0)?, op: r.get(1)?, ms: r.get::<_, i64>(2)? as u64, ok: r.get(3)?, model: r.get(4)?, host: r.get(5)?, effort: r.get(6)?, pixels: r.get::<_, i64>(7)? as u64, lines: r.get(8)?, requests: r.get(9)?, slots: r.get(10)? })
        })?
        .collect()
    }
    pub fn timing_summary(&self) -> Res<Vec<TimingGroup>> {
        let mut groups: std::collections::BTreeMap<(String, String, String, String, &'static str), Vec<(u64, bool)>> = Default::default();
        for t in self.timing_list(200_000)? {
            groups.entry((t.op, t.model, t.host, t.effort, size_of(t.pixels))).or_default().push((t.ms, t.ok));
        }
        Ok(groups
            .into_iter()
            .map(|((op, model, host, effort, size), mut v)| {
                v.sort();
                // Nearest rank: the value at or above that share of them.
                let at = |share: f64| v[((v.len() as f64 * share).ceil() as usize).clamp(1, v.len()) - 1].0;
                TimingGroup { op, model, host, effort, size: size.into(), count: v.len() as u64, failed: v.iter().filter(|x| !x.1).count() as u64, median_ms: at(0.5), p90_ms: at(0.9), max_ms: at(1.0) }
            })
            .collect())
    }
    pub fn timing_forget(&self, from: i64, to: i64) -> Res<()> {
        self.db.execute("DELETE FROM timings WHERE at>=? AND at<?", [from, to]).map(|_| ())
    }
    pub fn timing_clear(&self) -> Res<()> {
        self.db.execute("DELETE FROM timings", []).map(|_| ())
    }
    pub fn timing_trim(&self, now_ms: i64, days: i64, most: i64) -> Res<()> {
        self.db.execute("DELETE FROM timings WHERE at<? OR id NOT IN (SELECT id FROM timings ORDER BY id DESC LIMIT ?)", [now_ms - days * 86_400_000, most]).map(|_| ())
    }

    pub fn dev_forget(&self, from: i64, to: i64) -> Res<()> {
        self.dev_delete("DELETE FROM dev WHERE at>=? AND at<?", [from, to])
    }
    pub fn dev_clear(&self) -> Res<()> {
        self.dev_delete("DELETE FROM dev", [])
    }
    pub fn dev_trim(&self, now_ms: i64, days: i64, most: i64) -> Res<()> {
        self.dev_delete("DELETE FROM dev WHERE at<? OR id NOT IN (SELECT id FROM dev ORDER BY id DESC LIMIT ?)", [now_ms - days * 86_400_000, most])
    }

    /// Ids that retention says must go: older than `max_age_days`, then oldest-first until under `max_bytes`.
    pub fn expired(&self, now_ms: i64, max_age_days: u32, max_bytes: u64) -> Res<Vec<i64>> {
        let mut out = Vec::new();
        if max_age_days > 0 {
            let cut = now_ms - max_age_days as i64 * 86_400_000;
            let mut st = self.db.prepare("SELECT id FROM shots WHERE kept=0 AND taken_at<?")?;
            out = st.query_map([cut], |r| r.get(0))?.collect::<Res<_>>()?;
        }
        if max_bytes > 0 {
            let gone: std::collections::HashSet<i64> = out.iter().copied().collect();
            let mut st = self.db.prepare("SELECT id,bytes,kept FROM shots ORDER BY taken_at")?;
            let rows: Vec<(i64, i64, bool)> = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?.collect::<Res<_>>()?;
            // Kept pictures are never removed, so they aren't counted: otherwise enough of them would cost every new one.
            let mut total: i64 = rows.iter().filter(|r| !gone.contains(&r.0) && !r.2).map(|r| r.1).sum();
            for (id, b, kept) in rows {
                if total <= max_bytes as i64 {
                    break;
                }
                if !kept && !gone.contains(&id) {
                    total -= b;
                    out.push(id);
                }
            }
        }
        Ok(out)
    }

    /// Delete image files with no row (crash between encode and insert, or a failed unlink).
    pub fn sweep_orphans(&self) -> Res<u64> {
        let mut known = std::collections::HashSet::new();
        let mut st = self.db.prepare("SELECT path,thumb FROM shots")?;
        let mut rows = st.query([])?;
        while let Some(r) = rows.next()? {
            known.insert(self.root.join(r.get::<_, String>(0)?));
            known.insert(self.root.join(r.get::<_, String>(1)?));
        }
        let mut n = 0;
        let mut stack = vec![self.root.join("Shots")];
        while let Some(d) = stack.pop() {
            for e in std::fs::read_dir(&d).into_iter().flatten().flatten() {
                let p = e.path();
                match e.file_type() {
                    Ok(t) if t.is_dir() => stack.push(p),
                    Ok(t) if t.is_file() && !known.contains(&p) && std::fs::remove_file(&p).is_ok() => n += 1,
                    _ => {}
                }
            }
        }
        Ok(n)
    }
}

mod erased {
    pub trait Ser {
        fn json(&self) -> String;
    }
    impl<T: serde::Serialize> Ser for T {
        fn json(&self) -> String {
            serde_json::to_string(self).unwrap_or_default()
        }
    }
}

pub fn region(kind: SecretKind, rect: Rect, why: &str) -> Region {
    Region { kind: kind.as_str().into(), rect, why: why.into() }
}

#[cfg(test)]
mod timing_tests {
    use super::*;

    #[test]
    fn timings_are_summed_up_by_what_was_done_with_what() {
        let d = tempfile::tempdir().unwrap();
        let s = Store::open(d.path()).unwrap();
        let t = |at: i64, op: &str, ms: u64, ok: bool, model: &str, pixels: u64| Timing { at, op: op.into(), ms, ok, model: model.into(), host: "h:1".into(), effort: "off".into(), pixels, lines: 5, requests: 1, slots: 4 };
        let mut rows: Vec<Timing> = (1..=10).map(|i| t(i, "check", i as u64 * 100, i != 3, "a", 1_000_000)).collect();
        rows.push(t(11, "check", 50, true, "b", 1_000_000));
        rows.push(t(12, "check", 70, true, "a", 9_000_000));
        s.timing_add(&rows).unwrap();
        let g = s.timing_summary().unwrap();
        assert_eq!(g.len(), 3);
        let a = g.iter().find(|g| g.model == "a" && g.size == "under 2 MP").unwrap();
        assert_eq!((a.count, a.failed, a.median_ms, a.p90_ms, a.max_ms), (10, 1, 500, 900, 1000));
        assert_eq!(g.iter().find(|g| g.model == "a" && g.size != "under 2 MP").unwrap().size, "6 to 12 MP");
        assert_eq!(s.timing_list(2).unwrap().iter().map(|x| x.at).collect::<Vec<_>>(), [12, 11]);
        s.timing_forget(1, 11).unwrap();
        assert_eq!(s.timing_list(100).unwrap().len(), 2);
        s.timing_trim(13 + 86_400_000, 1, 100).unwrap();
        assert!(s.timing_list(100).unwrap().is_empty());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    pub fn shot(root: &Path, at: i64, body: &str, bytes: u64) -> NewShot {
        let p = format!("Shots/{at}.heic");
        let t = format!("Shots/{at}.t.heic");
        std::fs::write(root.join(&p), body).unwrap();
        std::fs::write(root.join(&t), body).unwrap();
        NewShot {
            moment: Moment { taken_at: at, app_name: "Safari".into(), bundle_id: "com.apple.Safari".into(), window_title: "Plan".into(), ..Default::default() },
            path: p, thumb_path: t, width: 10, height: 10, bytes, regions: vec![],
            lines: vec![IndexedLine { text: body.into(), rect: Rect { x: 0.0, y: 0.0, w: 1.0, h: 1.0 } }], ai_checked: true, check_model: "checker".into(),
        }
    }

    #[test]
    fn pictures_given_up_on_can_be_described_again() {
        let d = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(d.path().join("Shots")).unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let ids: Vec<i64> = (1..=4).map(|i| s.insert(&shot(d.path(), i, "x", 1)).unwrap()).collect();
        for _ in 0..3 {
            for id in &ids[..3] {
                s.bump_attempts(*id).unwrap();
            }
        }
        s.finish_index(ids[2], "done", "", &[], None, "", "m").unwrap();
        let st = s.stats().unwrap();
        assert_eq!((st.pending, st.given_up), (1, 2));
        assert_eq!(s.next_pending(&[]).unwrap().unwrap().0.id, ids[3]);
        // One by name, then the rest. A described picture is left alone.
        assert_eq!(s.describe_again(&[ids[1], ids[2]]).unwrap(), 1);
        assert_eq!((s.stats().unwrap().pending, s.stats().unwrap().given_up), (2, 1));
        assert_eq!(s.describe_again(&[]).unwrap(), 1);
        assert_eq!((s.stats().unwrap().pending, s.stats().unwrap().given_up), (3, 0));
        assert_eq!(s.next_pending(&[]).unwrap().unwrap().0.id, ids[0]);
    }

    #[test]
    fn a_vector_the_describe_pass_failed_to_make_is_made_again_after_upgrade() {
        let d = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(d.path().join("Shots")).unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let (a, b, c) = (s.insert(&shot(d.path(), 1, "x", 1)).unwrap(), s.insert(&shot(d.path(), 2, "y", 1)).unwrap(), s.insert(&shot(d.path(), 3, "z", 1)).unwrap());
        // As 0.1.25 left them: a failed vector stamped with the model.
        s.finish_index(a, "", "", &[], None, "m", "viewer").unwrap();
        s.finish_index(b, "", "", &[], Some(&[1.0, 0.0]), "m", "viewer").unwrap();
        s.finish_index(c, "", "", &[], None, "", "viewer").unwrap();
        s.db.execute_batch("PRAGMA user_version=1;").unwrap();
        assert_eq!(s.stale_count("m").unwrap(), 1, "only the never-embedded one with no model named");
        drop(s);
        let s = Store::open(d.path()).unwrap();
        assert_eq!(s.stale_count("m").unwrap(), 2);
        assert_eq!(s.next_stale("m", &[]).unwrap().unwrap().0.id, a);
        assert_eq!(s.next_stale("m", &[a]).unwrap().unwrap().0.id, c);
        // Once only: a vector later given up on stays given up on.
        s.set_embedding(a, None, "m").unwrap();
        drop(s);
        let s = Store::open(d.path()).unwrap();
        assert_eq!(s.next_stale("m", &[]).unwrap().unwrap().0.id, c);
    }

    #[test]
    fn a_picture_remembers_which_models_worked_on_it() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let id = s.insert(&shot(d.path(), 1, "words", 5)).unwrap();
        let got = s.get(id).unwrap().unwrap();
        assert_eq!((got.check_model.as_str(), got.describe_model.as_str()), ("checker", ""));
        s.finish_index(id, "A bill", "", &[], None, "m", "viewer").unwrap();
        assert_eq!(s.get(id).unwrap().unwrap().describe_model, "viewer");
    }

    #[test]
    fn a_picture_remembers_which_window_it_was_of_and_older_ones_say_nothing() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let mut n = shot(d.path(), 1, "words", 5);
        (n.moment.window_key, n.moment.window_front) = ("ab12-77".into(), true);
        let id = s.insert(&n).unwrap();
        let got = s.get(id).unwrap().unwrap().moment;
        assert_eq!((got.window_key.as_str(), got.window_front, got.background_window()), ("ab12-77", true, false));
        // A picture saved before this was kept still knows everything else it knew.
        let old = r#"{"taken_at":1,"trigger":"app","display":"Built-in","app_name":"Safari","bundle_id":"com.apple.Safari","window_title":"Plan","url":"","user_name":"dana","full_name":"Dana","host":"Mac","sessions":[],"running_apps":[]}"#;
        s.db.execute("UPDATE shots SET moment=? WHERE id=?", params![old, id]).unwrap();
        let got = s.get(id).unwrap().unwrap().moment;
        assert_eq!((got.app_name.as_str(), got.display.as_str(), got.window_key.as_str(), got.window_front, got.background_window()), ("Safari", "Built-in", "", false, false));
        let back = Moment { window_key: "ab12-78".into(), ..Default::default() };
        assert!(back.background_window());
    }

    /// A library made before the models were recorded opens, and its pictures say nothing rather than guess.
    #[test]
    fn an_older_library_gains_the_model_columns() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let id = s.insert(&shot(d.path(), 1, "words", 5)).unwrap();
        s.db.execute_batch("ALTER TABLE shots DROP COLUMN check_model; ALTER TABLE shots DROP COLUMN describe_model;").unwrap();
        drop(s);
        let s = Store::open(d.path()).unwrap();
        let got = s.get(id).unwrap().unwrap();
        assert_eq!((got.check_model.as_str(), got.describe_model.as_str()), ("", ""));
    }

    #[test]
    fn search_delete_leaves_nothing() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let id = s.insert(&shot(d.path(), 1, "zebraquartz invoice", 5)).unwrap();
        s.insert(&shot(d.path(), 2, "other words", 5)).unwrap();
        let q = |s: &Store, t: &str| s.search(&Filter { text: t.into(), ..Default::default() }, None, 10).unwrap().len();
        assert_eq!((q(&s, "zebraq"), q(&s, "\"invoice zebraquartz\""), q(&s, "plan -zebraquartz")), (1, 0, 1));
        assert!(s.finish_index(id, "A purplewalrus bill", "", &["bills".into()], Some(&[1.0, 0.0]), "m", "viewer").unwrap());
        assert_eq!((q(&s, "purplewalrus"), q(&s, "zebraquartz"), q(&s, "safari")), (1, 1, 2));
        assert_eq!(s.delete(&[id]).unwrap(), (1, 0));
        assert_eq!(q(&s, "zebraquartz"), 0);
        assert!(!s.finish_index(id, "ghostcaption", "", &[], None, "m", "viewer").unwrap());
        assert!(!d.path().join("Shots/1.heic").exists());
        drop(s);
        for f in ["index.sqlite", "index.sqlite-wal"] {
            let b = std::fs::read(d.path().join(f)).unwrap_or_default();
            for w in ["zebraquartz", "purplewalrus"] {
                assert!(!b.windows(w.len()).any(|x| x == w.as_bytes()), "{w} lingers in {f}");
            }
        }
    }

    #[test]
    fn hostile_queries_are_safe() {
        let d = tempfile::tempdir().unwrap();
        let s = Store::open(d.path()).unwrap();
        for t in ["\"", "a\" OR b", "NEAR(", "*", "-", "col:x", "' ; drop table shots", "((", "\0"] {
            s.search(&Filter { text: t.into(), ..Default::default() }, None, 5).unwrap_or_else(|e| panic!("{t:?}: {e}"));
        }
    }

    #[test]
    fn retention_respects_age_size_and_kept() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let day = 86_400_000;
        let ids: Vec<i64> = (1..=4).map(|i| s.insert(&shot(d.path(), i * day, "x", 100)).unwrap()).collect();
        s.set_kept(&ids[..1], true).unwrap();
        let now = 5 * day;
        assert_eq!(s.expired(now, 2, 0).unwrap(), vec![ids[1]]);
        // 300 bytes can go; the kept 100 are outside the budget.
        assert_eq!(s.expired(now, 0, 250).unwrap(), vec![ids[1]]);
        assert_eq!(s.expired(now, 0, 150).unwrap(), vec![ids[1], ids[2]]);
        assert_eq!(s.expired(now, 0, 0).unwrap(), Vec::<i64>::new());
    }

    #[test]
    fn the_oldest_picture_is_worked_on_first() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        // Saved out of order, as pictures that waited for the model are: the time it was taken decides, not the row.
        let late = s.insert(&shot(d.path(), 3000, "late", 1)).unwrap();
        let early = s.insert(&shot(d.path(), 1000, "early", 1)).unwrap();
        let mid = s.insert(&shot(d.path(), 2000, "mid", 1)).unwrap();
        assert_eq!(s.next_pending(&[]).unwrap().unwrap().0.id, early);
        assert_eq!(s.next_pending(&[early]).unwrap().unwrap().0.id, mid);
        for id in [late, early, mid] {
            s.finish_index(id, "", "", &[], Some(&[1.0, 0.0]), "m", "viewer").unwrap();
        }
        assert_eq!(s.next_shallow().unwrap().unwrap().0.id, early);
        assert_eq!(s.next_stale("other", &[]).unwrap().unwrap().0.id, early);
    }

    #[test]
    fn semantic_search_and_orphans() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let a = s.insert(&shot(d.path(), 1, "x", 1)).unwrap();
        let b = s.insert(&shot(d.path(), 2, "y", 1)).unwrap();
        s.finish_index(a, "", "", &[], Some(&[1.0, 0.0]), "m", "viewer").unwrap();
        s.finish_index(b, "", "", &[], Some(&[0.0, 1.0]), "m", "viewer").unwrap();
        let near = |model: &'static str| Near { vector: &[1.0, 0.0], model, floor: 0.58, band: 0.09 };
        let r = s.search(&Filter { text: "nomatch".into(), ..Default::default() }, Some(&near("m")), 10).unwrap();
        // A question put by another model finds nothing: its numbers mean something else.
        assert!(s.search(&Filter { text: "nomatch".into(), ..Default::default() }, Some(&near("other")), 10).unwrap().is_empty());
        // Until the pictures are remade for it, one at a time.
        assert_eq!(s.stale_count("other").unwrap(), 2);
        let (stale, body) = s.next_stale("other", &[]).unwrap().unwrap();
        assert!(!body.is_empty(), "the text goes with it, for the new vector");
        s.set_embedding(stale.id, Some(&[1.0, 0.0]), "other").unwrap();
        s.set_embedding(s.next_stale("other", &[]).unwrap().unwrap().0.id, None, "other").unwrap();
        assert_eq!((s.stale_count("other").unwrap(), s.stale_count("m").unwrap()), (0, 2));
        assert_eq!(s.search(&Filter { text: "nomatch".into(), ..Default::default() }, Some(&near("other")), 10).unwrap().len(), 1);
        assert_eq!(r.iter().map(|x| x.id).collect::<Vec<_>>(), [a]);
        std::fs::write(d.path().join("Shots/stray.heic"), "x").unwrap();
        assert_eq!(s.sweep_orphans().unwrap(), 1);
        assert!(d.path().join("Shots/1.heic").exists());
    }

    #[test]
    fn the_developer_log_goes_when_its_picture_does() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let mk = |s: &mut Store, at: i64| s.insert(&NewShot { moment: Moment { taken_at: at, ..Default::default() }, path: format!("Shots/{at}"), thumb_path: format!("Shots/{at}t"), width: 1, height: 1, bytes: 1, regions: vec![], lines: vec![], ai_checked: true, check_model: String::new() }).unwrap();
        let (a, b) = (mk(&mut s, 100), mk(&mut s, 200));
        let e = |shot, at| DevEntry { shot_id: shot, at, kind: "check".into(), request: format!("zebra{at}"), ..Default::default() };
        for (shot, at) in [(Some(a), 150), (Some(b), 250), (None, 300)] {
            s.dev_add(&e(shot, at)).unwrap();
        }
        // Newest first, in pages.
        let all = s.dev_list(10, None).unwrap();
        assert_eq!(all.iter().map(|x| x.at).collect::<Vec<_>>(), vec![300, 250, 150]);
        assert_eq!(s.dev_list(1, Some(all[0].id)).unwrap()[0].at, 250);
        s.delete(&[a]).unwrap();
        assert_eq!(s.dev_list(10, None).unwrap().len(), 2);
        // A picture that's already gone takes no more notes.
        assert!(s.dev_add(&e(Some(a), 400)).is_err());
        s.dev_forget(240, 260).unwrap();
        assert_eq!(s.dev_list(10, None).unwrap().iter().map(|x| x.at).collect::<Vec<_>>(), vec![300]);
        s.dev_clear().unwrap();
        assert!(s.dev_list(10, None).unwrap().is_empty());
        drop(s);
        let raw: Vec<u8> = ["index.sqlite", "index.sqlite-wal"].iter().flat_map(|f| std::fs::read(d.path().join(f)).unwrap_or_default()).collect();
        assert!(!String::from_utf8_lossy(&raw).contains("zebra"));
    }

    #[test]
    fn the_developer_log_is_bounded() {
        let d = tempfile::tempdir().unwrap();
        let s = Store::open(d.path()).unwrap();
        let now = 100 * 86_400_000;
        for i in 0..30 {
            s.dev_add(&DevEntry { at: now - i * 86_400_000, ..Default::default() }).unwrap();
        }
        s.dev_trim(now, 7, 1000).unwrap();
        assert_eq!(s.dev_list(100, None).unwrap().len(), 8);
        s.dev_trim(now, 7, 3).unwrap();
        assert_eq!(s.dev_list(100, None).unwrap().len(), 3);
    }

    #[test]
    fn kept_pictures_over_the_limit_do_not_cost_every_new_one() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        let mut mk = |at: i64, bytes: u64| s.insert(&NewShot { moment: Moment { taken_at: at, ..Default::default() }, path: format!("Shots/{at}"), thumb_path: format!("Shots/{at}t"), width: 1, height: 1, bytes, regions: vec![], lines: vec![], ai_checked: true, check_model: String::new() }).unwrap();
        let (a, b, c, e) = (mk(1, 100), mk(2, 100), mk(3, 10), mk(4, 60));
        s.set_kept(&[a, b], true).unwrap();
        // Kept ones are outside the budget: only what can be removed is counted against it.
        assert_eq!(s.expired(10, 0, 150).unwrap(), Vec::<i64>::new());
        assert_eq!(s.expired(10, 0, 65).unwrap(), vec![c]);
        let _ = e;
    }

    #[test]
    fn activity_is_kept_listed_and_forgotten() {
        let d = tempfile::tempdir().unwrap();
        let s = Store::open(d.path()).unwrap();
        let span = |start, end, app: &str| ActivitySpan { start, end, app: app.into(), title: "zebra-title".into(), others: vec![crate::activity::OpenWindow { app: "Notes".into(), ..Default::default() }], ..Default::default() };
        let mut called = span(100, 200, "A");
        (called.call, called.url) = (true, "github.com".into());
        let a = s.activity_open(&called).unwrap();
        assert!(s.activity_list(0, 1000, 10).unwrap().iter().all(|x| x.call && x.url == "github.com"));
        s.activity_open(&span(200, 300, "B")).unwrap();
        s.activity_open(&span(300, 900, "C")).unwrap();
        s.activity_extend(a, 150).unwrap();
        assert_eq!(s.activity_list(0, 1000, 10).unwrap()[0].end, 200, "never shortened");
        let got = s.activity_list(150, 250, 10).unwrap();
        assert_eq!(got.iter().map(|x| x.app.as_str()).collect::<Vec<_>>(), ["A", "B"]);
        assert_eq!(got[0].others[0].app, "Notes");
        // Forget 250..260: only B touches it.
        s.activity_forget(250, 260).unwrap();
        let left: Vec<(String, i64, i64)> = s.activity_list(0, 1000, 10).unwrap().into_iter().map(|x| (x.app, x.start, x.end)).collect();
        assert_eq!(left, [("A".to_owned(), 100, 200), ("C".to_owned(), 300, 900)]);
        // Forget 180..190, inside A: all of A goes. Then the middle of C: all of C.
        s.activity_forget(180, 190).unwrap();
        assert_eq!(s.activity_list(0, 1000, 10).unwrap().len(), 1);
        s.activity_open(&span(10, 20, "D")).unwrap();
        s.activity_forget(400, 500).unwrap();
        assert_eq!(s.activity_list(0, 1000, 10).unwrap().len(), 1);
        s.activity_expire(500).unwrap();
        assert!(s.activity_list(0, 1000, 10).unwrap().is_empty());
        drop(s);
        let raw: Vec<u8> = ["index.sqlite", "index.sqlite-wal"].iter().flat_map(|f| std::fs::read(d.path().join(f)).unwrap_or_default()).collect();
        assert!(!String::from_utf8_lossy(&raw).contains("zebra-title"));
    }

    #[test]
    fn pictures_can_be_listed_by_display() {
        let d = tempfile::tempdir().unwrap();
        let mut s = Store::open(d.path()).unwrap();
        for (at, display) in [(1, "Built-in Display"), (2, "Studio Display"), (3, "Studio Display"), (4, "")] {
            let mut n = shot(d.path(), at, "x", 10);
            n.moment.display = display.into();
            s.insert(&n).unwrap();
        }
        let got = s.list(&Filter { display: Some("Studio Display".into()), ..Default::default() }, 10, 0).unwrap();
        assert_eq!(got.iter().map(|x| x.moment.taken_at).collect::<Vec<_>>(), [3, 2]);
        assert_eq!(s.ids_matching(&Filter { display: Some("Built-in Display".into()), ..Default::default() }).unwrap().len(), 1);
        let all: Vec<(String, u64)> = s.displays().unwrap().into_iter().map(|a| (a.name, a.count)).collect();
        assert_eq!(all, [("Studio Display".to_owned(), 2), ("Built-in Display".to_owned(), 1)]);
    }
}
