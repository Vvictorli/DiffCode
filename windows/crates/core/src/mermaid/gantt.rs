//! Gantt charts: tasks in sections along a dated axis, each from a date or after other tasks, for a duration or
//! until a date or another task; done, active, critical and milestone tasks; days left out (`excludes`); a title.
//! Dates are read in the chart's `dateFormat` and the axis is written in its `axisFormat`, as Mermaid does, all in
//! universal time.

use super::flowchart::titled;
use super::shapes;
use super::text::{Block, Fonts, Label};
use super::{error, Align, Diagram, DiagramError, Paint, Point, Rect, Role, Shape, Source};

const SECOND: f64 = 1000.0;
const MINUTE: f64 = 60.0 * SECOND;
const HOUR: f64 = 60.0 * MINUTE;
const DAY: f64 = 24.0 * HOUR;
/// The furthest from 1970 a time may be, as in JavaScript: a hundred million days either way.
const LIMIT: f64 = 1e8 * DAY;

const MONTHS: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const WEEKDAYS: [&str; 7] = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Unit {
    Millisecond,
    Second,
    Minute,
    Hour,
    Day,
    Week,
    Month,
    Year,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Task {
    pub name: String,
    pub id: String,
    pub section: usize,
    /// Milliseconds since 1970 began, in universal time.
    pub start: f64,
    pub end: f64,
    pub done: bool,
    pub active: bool,
    pub crit: bool,
    pub milestone: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Gantt {
    pub title: Option<String>,
    pub date_format: String,
    pub axis_format: Option<String>,
    pub tick: Option<(u32, Unit)>,
    pub sections: Vec<String>,
    pub tasks: Vec<Task>,
    pub excludes: Vec<String>,
    pub top_axis: bool,
    pub compact: bool,
}

pub(crate) fn layout(source: &Source, fonts: &mut Fonts) -> Result<Diagram, DiagramError> {
    let gantt = parse(source)?;
    let title = gantt.title.clone().or_else(|| source.title.clone());
    Ok(draw(&gantt, title.as_deref(), fonts))
}

// MARK: - Reading

/// A task as written, before its dates are worked out.
struct Raw {
    name: String,
    section: usize,
    tags: [bool; 4],
    id: String,
    start: Option<String>,
    end: String,
    line: usize,
}

pub(crate) fn parse(source: &Source) -> Result<Gantt, DiagramError> {
    let (_, lines) = source.body();
    let mut g = Gantt {
        title: None,
        date_format: "YYYY-MM-DD".to_string(),
        axis_format: None,
        tick: None,
        sections: Vec::new(),
        tasks: Vec::new(),
        excludes: Vec::new(),
        top_axis: false,
        compact: false,
    };
    let mut raws: Vec<Raw> = Vec::new();
    let mut includes: Vec<String> = Vec::new();
    let mut inclusive = false;
    let mut count = 0;
    for (number, line) in lines {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let (word, rest) = match line.find(char::is_whitespace) {
            Some(i) => (&line[..i], line[i..].trim()),
            None => (line, ""),
        };
        match word {
            "title" => g.title = Some(rest.to_string()).filter(|t| !t.is_empty()),
            "dateFormat" => g.date_format = rest.to_string(),
            "axisFormat" => g.axis_format = Some(rest.to_string()),
            "tickInterval" => g.tick = Some(tick_interval(rest).ok_or_else(|| error(format!("unknown tick interval `{rest}`"), *number))?),
            "excludes" => g.excludes.extend(rest.split([',', ' ']).map(|s| s.trim().to_ascii_lowercase()).filter(|s| !s.is_empty())),
            "includes" => includes.extend(rest.split([',', ' ']).map(|s| s.trim().to_string()).filter(|s| !s.is_empty())),
            "inclusiveEndDates" => inclusive = true,
            "topAxis" => g.top_axis = true,
            "displayMode" => g.compact = rest == "compact",
            "todayMarker" | "weekday" | "weekend" | "click" => {}
            "section" => g.sections.push(rest.to_string()),
            _ => {
                let Some((name, data)) = line.split_once(':') else {
                    return Err(error(format!("unknown statement `{line}`"), *number));
                };
                if g.sections.is_empty() {
                    g.sections.push(String::new());
                }
                let mut items: Vec<&str> = data.split(',').map(str::trim).collect();
                let mut tags = [false; 4];
                while let Some(tag) = items.first().and_then(|t| ["done", "active", "crit", "milestone"].iter().position(|x| x == t)) {
                    tags[tag] = true;
                    items.remove(0);
                }
                let mut auto_id = || {
                    count += 1;
                    format!("task{count}")
                };
                let (id, start, end) = match items.as_slice() {
                    [end] => (auto_id(), None, end.to_string()),
                    [start, end] => (auto_id(), Some(start.to_string()), end.to_string()),
                    [id, start, end] => (id.to_string(), Some(start.to_string()), end.to_string()),
                    _ => return Err(error("a task is `name : [tags,] [id,] [start,] end`", *number)),
                };
                raws.push(Raw { name: name.trim().to_string(), section: g.sections.len() - 1, tags, id, start, end, line: *number });
            }
        }
    }
    g.tasks = resolve(&raws, &g.date_format, &g.excludes, &includes, inclusive)?;
    Ok(g)
}

fn tick_interval(text: &str) -> Option<(u32, Unit)> {
    let digits: String = text.chars().take_while(|c| c.is_ascii_digit()).collect();
    let every: u32 = digits.parse().ok().filter(|n| *n > 0)?;
    let unit = match &text[digits.len()..] {
        "millisecond" => Unit::Millisecond,
        "second" => Unit::Second,
        "minute" => Unit::Minute,
        "hour" => Unit::Hour,
        "day" => Unit::Day,
        "week" => Unit::Week,
        "month" => Unit::Month,
        _ => return None,
    };
    Some((every, unit))
}

/// The tasks' dates, worked out in as many rounds as tasks that wait on later ones need.
fn resolve(raws: &[Raw], format: &str, excludes: &[String], includes: &[String], inclusive: bool) -> Result<Vec<Task>, DiagramError> {
    let mut times: Vec<Option<(f64, f64)>> = vec![None; raws.len()];
    let find = |id: &str| raws.iter().position(|r| r.id == id);
    loop {
        let mut progress = false;
        for i in 0..raws.len() {
            if times[i].is_some() {
                continue;
            }
            let raw = &raws[i];
            let start = match raw.start.as_deref() {
                None if i == 0 => return Err(error("the first task needs a start", raw.line)),
                None => match times[i - 1] {
                    Some((_, end)) => end,
                    None => continue,
                },
                Some(text) => match text.strip_prefix("after ") {
                    Some(ids) => {
                        let known: Vec<usize> = ids.split_whitespace().filter_map(find).collect();
                        if known.is_empty() {
                            return Err(error(format!("no task called `{}`", ids.trim()), raw.line));
                        }
                        if known.iter().any(|&k| times[k].is_none()) {
                            continue;
                        }
                        known.iter().filter_map(|&k| times[k].map(|t| t.1)).fold(f64::MIN, f64::max)
                    }
                    None => parse_date(text, format).or_else(|| loose_date(text)).ok_or_else(|| error(format!("`{text}` is not a date"), raw.line))?,
                },
            };
            let end_text = raw.end.as_str();
            let end = if let Some(ids) = end_text.strip_prefix("until ") {
                let known: Vec<usize> = ids.split_whitespace().filter_map(find).collect();
                if known.is_empty() {
                    return Err(error(format!("no task called `{}`", ids.trim()), raw.line));
                }
                if known.iter().any(|&k| times[k].is_none()) {
                    continue;
                }
                known.iter().filter_map(|&k| times[k].map(|t| t.0)).fold(f64::MAX, f64::min)
            } else if let Some(date) = parse_date(end_text, format) {
                if inclusive {
                    date + DAY
                } else {
                    date
                }
            } else if let Some((value, unit)) = duration(end_text) {
                let mut end = add(start, value, unit);
                // Days left out push the end later, one day for each (looked for over a century at most).
                if !excludes.is_empty() {
                    let mut day = start + DAY;
                    while day <= end && day - start <= 36_525.0 * DAY {
                        if excluded(day, format, excludes, includes) {
                            end += DAY;
                        }
                        day += DAY;
                    }
                }
                end
            } else {
                start
            };
            if end.is_nan() || end.abs() > LIMIT {
                return Err(error("this task ends too far away", raw.line));
            }
            times[i] = Some((start, end.max(start)));
            progress = true;
        }
        if !progress {
            break;
        }
    }
    raws.iter()
        .zip(&times)
        .map(|(raw, time)| {
            let (start, end) = time.ok_or_else(|| error("this task waits on tasks that wait on it", raw.line))?;
            Ok(Task {
                name: raw.name.clone(),
                id: raw.id.clone(),
                section: raw.section,
                start,
                end,
                done: raw.tags[0],
                active: raw.tags[1],
                crit: raw.tags[2],
                milestone: raw.tags[3],
            })
        })
        .collect()
}

fn excluded(t: f64, format: &str, excludes: &[String], includes: &[String]) -> bool {
    let day = (t / DAY).floor();
    let same_day = |text: &String| parse_date(text, format).is_some_and(|d| (d / DAY).floor() == day);
    if includes.iter().any(same_day) {
        return false;
    }
    let weekday = weekday(t);
    if excludes.iter().any(|e| e == "weekends") && (weekday == 0 || weekday == 6) {
        return true;
    }
    excludes.iter().any(|e| e.eq_ignore_ascii_case(WEEKDAYS[weekday]) || same_day(e))
}

/// `3d`, `1.5h`, `2w`, `30m`, `1M`, `1y`, `500ms`.
fn duration(text: &str) -> Option<(f64, Unit)> {
    let number: String = text.chars().take_while(|c| c.is_ascii_digit() || *c == '.').collect();
    let value: f64 = number.parse().ok()?;
    let unit = match &text[number.len()..] {
        "ms" => Unit::Millisecond,
        "s" => Unit::Second,
        "m" => Unit::Minute,
        "h" => Unit::Hour,
        "d" => Unit::Day,
        "w" => Unit::Week,
        "M" => Unit::Month,
        "y" => Unit::Year,
        _ => return None,
    };
    Some((value, unit))
}

fn add(t: f64, value: f64, unit: Unit) -> f64 {
    match unit {
        Unit::Millisecond => t + value,
        Unit::Second => t + value * SECOND,
        Unit::Minute => t + value * MINUTE,
        Unit::Hour => t + value * HOUR,
        Unit::Day => t + value * DAY,
        Unit::Week => t + value * 7.0 * DAY,
        Unit::Month | Unit::Year if value.abs() > 1e6 => f64::INFINITY,
        Unit::Month => add_months(t, value.round() as i64),
        Unit::Year => add_months(t, (value * 12.0).round() as i64),
    }
}

fn add_months(t: f64, months: i64) -> f64 {
    let days = (t / DAY).floor() as i64;
    let within = t - days as f64 * DAY;
    let (y, m, d) = civil(days);
    let total = y * 12 + (m - 1) + months;
    let (y, m) = (total.div_euclid(12), total.rem_euclid(12) + 1);
    let d = d.min(month_days(y, m));
    days_from_civil(y, m, d) as f64 * DAY + within
}

// MARK: - Dates

/// Days since 1970-01-01 of a date in the proleptic Gregorian calendar.
fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// The date of a day counted from 1970-01-01.
fn civil(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (yoe + era * 400 + if m <= 2 { 1 } else { 0 }, m, d)
}

fn month_days(y: i64, m: i64) -> i64 {
    match m {
        2 if (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

/// 0 for Sunday.
fn weekday(t: f64) -> usize {
    ((t / DAY).floor() as i64 + 4).rem_euclid(7) as usize
}

/// The parts of a date and time, as read or to be written.
struct Parts {
    year: i64,
    month: i64,
    day: i64,
    hour: i64,
    minute: i64,
    second: i64,
    milli: i64,
}

fn parts(t: f64) -> Parts {
    let days = (t / DAY).floor() as i64;
    let (year, month, day) = civil(days);
    let rest = (t - days as f64 * DAY).round() as i64;
    Parts { year, month, day, hour: rest / 3_600_000, minute: rest / 60_000 % 60, second: rest / 1000 % 60, milli: rest % 1000 }
}

/// A date read strictly in a Day.js format (`YYYY-MM-DD`, `DD/MM/YYYY HH:mm`, `X`…).
pub(crate) fn parse_date(text: &str, format: &str) -> Option<f64> {
    const TOKENS: [&str; 26] = [
        "YYYY", "MMMM", "dddd", "SSS", "MMM", "ddd", "YY", "MM", "Do", "DD", "HH", "hh", "mm", "ss", "SS", "dd", "ZZ", "M", "D", "H", "h", "m", "s", "S", "A",
        "a",
    ];
    let text = text.trim();
    let format = format.trim();
    let mut p = Parts { year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0, milli: 0 };
    let mut pm: Option<bool> = None;
    let mut offset = 0i64;
    let (mut i, mut j) = (0usize, 0usize);
    let digits = |j: &mut usize, min: usize, max: usize| -> Option<i64> {
        let run: String = text[*j..].chars().take(max).take_while(|c| c.is_ascii_digit()).collect();
        if run.len() < min {
            return None;
        }
        *j += run.len();
        run.parse().ok()
    };
    while i < format.len() {
        let rest = &format[i..];
        if rest.starts_with('[') {
            let close = rest.find(']')?;
            let literal = &rest[1..close];
            if !text[j..].starts_with(literal) {
                return None;
            }
            j += literal.len();
            i += close + 1;
            continue;
        }
        if rest.starts_with('X') || rest.starts_with('x') {
            let number: String = text[j..].chars().take_while(|c| c.is_ascii_digit() || *c == '.' || *c == '-').collect();
            let value: f64 = number.parse().ok()?;
            let t = if rest.starts_with('X') { value * SECOND } else { value };
            return (j + number.len() == text.len() && t.abs() <= LIMIT).then_some(t);
        }
        let Some(token) = TOKENS.iter().find(|t| rest.starts_with(**t)) else {
            let c = rest.chars().next()?;
            if !text[j..].starts_with(c) {
                return None;
            }
            i += c.len_utf8();
            j += c.len_utf8();
            continue;
        };
        match *token {
            "YYYY" => p.year = digits(&mut j, 4, 4)?,
            "YY" => {
                let v = digits(&mut j, 2, 2)?;
                p.year = if v > 68 { 1900 + v } else { 2000 + v };
            }
            "MMMM" | "MMM" => {
                let lower = text[j..].to_ascii_lowercase();
                let (k, length) = MONTHS.iter().enumerate().find_map(|(k, name)| {
                    let name = name.to_ascii_lowercase();
                    let length = if *token == "MMM" { 3 } else { name.len() };
                    lower.starts_with(&name[..length]).then_some((k, length))
                })?;
                p.month = k as i64 + 1;
                j += length;
            }
            "MM" => p.month = digits(&mut j, 2, 2)?,
            "M" => p.month = digits(&mut j, 1, 2)?,
            "DD" => p.day = digits(&mut j, 2, 2)?,
            "D" => p.day = digits(&mut j, 1, 2)?,
            "Do" => {
                p.day = digits(&mut j, 1, 2)?;
                let suffix: String = text[j..].chars().take(2).collect();
                if !["st", "nd", "rd", "th"].contains(&suffix.as_str()) {
                    return None;
                }
                j += 2;
            }
            "HH" | "hh" => p.hour = digits(&mut j, 2, 2)?,
            "H" | "h" => p.hour = digits(&mut j, 1, 2)?,
            "mm" => p.minute = digits(&mut j, 2, 2)?,
            "m" => p.minute = digits(&mut j, 1, 2)?,
            "ss" => p.second = digits(&mut j, 2, 2)?,
            "s" => p.second = digits(&mut j, 1, 2)?,
            "SSS" => p.milli = digits(&mut j, 3, 3)?,
            "SS" => p.milli = digits(&mut j, 2, 2)? * 10,
            "S" => p.milli = digits(&mut j, 1, 1)? * 100,
            "A" | "a" => {
                let word: String = text[j..].chars().take(2).collect::<String>().to_ascii_lowercase();
                pm = Some(match word.as_str() {
                    "am" => false,
                    "pm" => true,
                    _ => return None,
                });
                j += 2;
            }
            "dddd" | "ddd" | "dd" => {
                let letters: usize = text[j..].chars().take_while(|c| c.is_alphabetic()).map(char::len_utf8).sum();
                if letters == 0 {
                    return None;
                }
                j += letters;
            }
            "ZZ" => {
                let sign = match text[j..].chars().next()? {
                    '+' => 1,
                    '-' => -1,
                    _ => return None,
                };
                j += 1;
                let hours = digits(&mut j, 2, 2)?;
                if text[j..].starts_with(':') {
                    j += 1;
                }
                let minutes = digits(&mut j, 2, 2)?;
                offset = sign * (hours * 60 + minutes);
            }
            _ => return None,
        }
        i += token.len();
    }
    if j != text.len() {
        return None;
    }
    if let Some(pm) = pm {
        if !(1..=12).contains(&p.hour) {
            return None;
        }
        p.hour = p.hour % 12 + if pm { 12 } else { 0 };
    }
    let valid = (1..=12).contains(&p.month) && p.day >= 1 && p.day <= month_days(p.year, p.month) && p.hour < 24 && p.minute < 60 && p.second < 60;
    if !valid {
        return None;
    }
    let days = days_from_civil(p.year, p.month, p.day);
    Some(days as f64 * DAY + (p.hour * 3_600_000 + p.minute * 60_000 + p.second * 1000 + p.milli - offset * 60_000) as f64)
}

/// A date written the common ways, for a start that does not follow the chart's format.
fn loose_date(text: &str) -> Option<f64> {
    ["YYYY-MM-DD", "YYYY-MM-DDTHH:mm", "YYYY-MM-DDTHH:mm:ss", "YYYY-MM-DD HH:mm", "YYYY-MM-DD HH:mm:ss", "YYYY/MM/DD", "YYYY/M/D"]
        .iter()
        .find_map(|f| parse_date(text, f))
}

/// A time written in a d3 format (`%Y-%m-%d`, `%b %e`, `%H:%M`…).
pub(crate) fn format_date(t: f64, format: &str) -> String {
    let p = parts(t);
    let weekday = weekday(t);
    let day_of_year = days_from_civil(p.year, p.month, p.day) - days_from_civil(p.year, 1, 1) + 1;
    let mut out = String::new();
    let mut chars = format.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '%' {
            out.push(c);
            continue;
        }
        let pad = match chars.peek() {
            Some('-') => {
                chars.next();
                Some("")
            }
            Some('_') => {
                chars.next();
                Some(" ")
            }
            Some('0') => {
                chars.next();
                Some("0")
            }
            _ => None,
        };
        let Some(code) = chars.next() else { break };
        let number = |value: i64, width: usize, default: &str| -> String {
            let fill = pad.unwrap_or(default);
            let digits = value.to_string();
            if fill.is_empty() || digits.len() >= width {
                digits
            } else {
                format!("{}{digits}", fill.repeat(width - digits.len()))
            }
        };
        let text = match code {
            'Y' => p.year.to_string(),
            'y' => number(p.year.rem_euclid(100), 2, "0"),
            'm' => number(p.month, 2, "0"),
            'd' => number(p.day, 2, "0"),
            'e' => number(p.day, 2, " "),
            'H' => number(p.hour, 2, "0"),
            'I' => number((p.hour + 11) % 12 + 1, 2, "0"),
            'M' => number(p.minute, 2, "0"),
            'S' => number(p.second, 2, "0"),
            'L' => number(p.milli, 3, "0"),
            'j' => number(day_of_year, 3, "0"),
            'p' => (if p.hour < 12 { "AM" } else { "PM" }).to_string(),
            'a' => WEEKDAYS[weekday][..3].to_string(),
            'A' => WEEKDAYS[weekday].to_string(),
            'b' | 'h' => MONTHS[(p.month - 1) as usize][..3].to_string(),
            'B' => MONTHS[(p.month - 1) as usize].to_string(),
            'w' => weekday.to_string(),
            'u' => (if weekday == 0 { 7 } else { weekday }).to_string(),
            'U' => number((day_of_year + 6 - weekday as i64) / 7, 2, "0"),
            'W' => number((day_of_year + 6 - (weekday as i64 + 6) % 7) / 7, 2, "0"),
            '%' => "%".to_string(),
            other => format!("%{other}"),
        };
        out.push_str(&text);
    }
    out
}

/// The time as the test cases print it: the date, and the time of day when there is one.
#[cfg(test)]
pub(crate) fn describe_time(t: f64) -> String {
    let p = parts(t);
    if p.hour == 0 && p.minute == 0 && p.second == 0 && p.milli == 0 {
        format_date(t, "%Y-%m-%d")
    } else {
        format_date(t, "%Y-%m-%d %H:%M")
    }
}

// MARK: - Drawing

/// Times for ticks: every so many units, on round values, from `start` to `end`.
fn ticks(start: f64, end: f64, every: u32, unit: Unit) -> Vec<f64> {
    let every = every.max(1) as i64;
    let mut out = Vec::new();
    match unit {
        Unit::Millisecond | Unit::Second | Unit::Minute | Unit::Hour => {
            let step = every as f64
                * match unit {
                    Unit::Millisecond => 1.0,
                    Unit::Second => SECOND,
                    Unit::Minute => MINUTE,
                    _ => HOUR,
                };
            let mut t = (start / step).ceil() * step;
            while t <= end && out.len() < 1000 {
                out.push(t);
                t += step;
            }
        }
        Unit::Day | Unit::Week => {
            let first = (start / DAY).ceil() as i64;
            let mut day = first;
            while day as f64 * DAY <= end && out.len() < 1000 && day - first < 400_000 {
                let keep = match unit {
                    Unit::Day => (civil(day).2 - 1) % every == 0,
                    _ => (day + 4).rem_euclid(7) == 0 && (day + 4).div_euclid(7) % every == 0,
                };
                if keep {
                    out.push(day as f64 * DAY);
                }
                day += 1;
            }
        }
        Unit::Month | Unit::Year => {
            let months = if unit == Unit::Year { every * 12 } else { every };
            let (y, m, _) = civil((start / DAY).floor() as i64);
            let first = y * 12 + (m - 1);
            let mut index = first;
            loop {
                let (y, m) = (index.div_euclid(12), index.rem_euclid(12) + 1);
                let t = days_from_civil(y, m, 1) as f64 * DAY;
                if t > end || out.len() >= 1000 || index - first > 120_000 {
                    break;
                }
                if t >= start && index.rem_euclid(months) == 0 {
                    out.push(t);
                }
                index += 1;
            }
        }
    }
    out
}

/// The intervals ticks may come at, as d3 has them, with their lengths.
const STEPS: [(u32, Unit, f64); 18] = [
    (1, Unit::Second, SECOND),
    (5, Unit::Second, 5.0 * SECOND),
    (15, Unit::Second, 15.0 * SECOND),
    (30, Unit::Second, 30.0 * SECOND),
    (1, Unit::Minute, MINUTE),
    (5, Unit::Minute, 5.0 * MINUTE),
    (15, Unit::Minute, 15.0 * MINUTE),
    (30, Unit::Minute, 30.0 * MINUTE),
    (1, Unit::Hour, HOUR),
    (3, Unit::Hour, 3.0 * HOUR),
    (6, Unit::Hour, 6.0 * HOUR),
    (12, Unit::Hour, 12.0 * HOUR),
    (1, Unit::Day, DAY),
    (2, Unit::Day, 2.0 * DAY),
    (1, Unit::Week, 7.0 * DAY),
    (1, Unit::Month, 30.0 * DAY),
    (3, Unit::Month, 91.0 * DAY),
    (1, Unit::Year, 365.0 * DAY),
];

/// The series colours sections take in turn: none that could pass for a critical (red), done (grey) or active task.
const SECTION_COLORS: [u8; 9] = [4, 2, 1, 6, 5, 8, 9, 0, 11];

fn draw(g: &Gantt, title: Option<&str>, fonts: &mut Fonts) -> Diagram {
    let f = fonts.size;
    let size = f * 0.9;
    let mut out: Vec<Shape> = Vec::new();
    if g.tasks.is_empty() {
        titled(&mut out, title, fonts);
        return Diagram { width: 0.0, height: 0.0, shapes: out };
    }
    let row = f * 1.9;
    let bar = f * 1.35;
    let half = bar * 0.55;
    let width = f * 40.0;
    let t0 = g.tasks.iter().map(|t| t.start).fold(f64::MAX, f64::min);
    let mut t1 = g.tasks.iter().map(|t| t.end).fold(f64::MIN, f64::max);
    if t1 <= t0 {
        t1 = t0 + DAY;
    }

    // Sections in the order written, each with its tasks in rows.
    let sections: Vec<usize> = (0..g.sections.len()).filter(|s| g.tasks.iter().any(|t| t.section == *s)).collect();
    let titles: Vec<Block> = g.sections.iter().map(|s| fonts.lay(&Label::parse(s), size, false, Some(f * 10.0))).collect();
    let left = sections.iter().map(|&s| titles[s].w).fold(0.0, f32::max);
    let x0 = if left > 0.0 { left + f * 1.2 } else { 0.0 };
    let x = |t: f64| x0 + ((t - t0) / (t1 - t0)) as f32 * width;
    let axis_room = f * 1.6;
    let top = if g.top_axis { axis_room } else { 0.0 };
    // Each task on a row of its own, or in compact mode on the first row of its section that is free by then.
    let mut row_y = vec![0.0f32; g.tasks.len()];
    let mut bands: Vec<(usize, f32, f32)> = Vec::new();
    let mut y = top;
    for &s in &sections {
        // How far along each row is taken, a milestone's diamond included.
        let mut ends: Vec<f32> = Vec::new();
        for (i, task) in g.tasks.iter().enumerate().filter(|(_, t)| t.section == s) {
            let (a, b) = (x(task.start), x(task.end));
            let (a, b) = if task.milestone { ((a + b) / 2.0 - half, (a + b) / 2.0 + half) } else { (a, b) };
            let slot = if g.compact { ends.iter().position(|&e| e <= a + 0.5) } else { None };
            let slot = slot.unwrap_or_else(|| {
                ends.push(f32::MIN);
                ends.len() - 1
            });
            ends[slot] = b;
            row_y[i] = y + slot as f32 * row;
        }
        let height = ends.len().max(1) as f32 * row;
        bands.push((s, y, height));
        y += height;
    }
    let bottom = y;

    for (k, &(_, band_top, height)) in bands.iter().enumerate() {
        if k % 2 == 0 {
            out.push(shapes::rect(Rect::new(0.0, band_top, x0 + width, height), 0.0, Paint::Role(Role::Stripe), Paint::None, 0.0));
        }
    }

    // Days left out, shaded across every row.
    if !g.excludes.is_empty() && (t1 - t0) / DAY <= 400.0 {
        let mut day = (t0 / DAY).floor() * DAY;
        while day < t1 {
            if excluded(day, &g.date_format, &g.excludes, &[]) {
                let (a, b) = (x(day.max(t0)), x((day + DAY).min(t1)));
                out.push(shapes::rect(Rect::new(a, top, b - a, bottom - top), 0.0, Paint::Role(Role::Stripe), Paint::None, 0.0));
            }
            day += DAY;
        }
    }

    // The axis: ticks as far apart as their labels need, lines across the rows.
    let format = g.axis_format.clone().unwrap_or_else(|| "%Y-%m-%d".to_string());
    let label_w = fonts.width(&format_date(t1, &format), f * 0.8, false) + f;
    let fits = |count: usize| count as f32 * label_w <= width + label_w;
    let mut chosen = g.tick.map(|(every, unit)| ticks(t0, t1, every, unit));
    if chosen.as_ref().is_some_and(|t| t.len() > 400) {
        chosen = None;
    }
    let tick_times = chosen.unwrap_or_else(|| {
        let target = (t1 - t0) / 10.0;
        let mut k = STEPS.iter().position(|s| s.2 >= target).unwrap_or(STEPS.len() - 1);
        if k > 0 && target / STEPS[k - 1].2 < STEPS[k].2 / target {
            k -= 1;
        }
        loop {
            let (every, unit, _) = STEPS[k];
            let found = ticks(t0, t1, every, unit);
            if fits(found.len()) {
                break found;
            }
            if k + 1 == STEPS.len() {
                // Many years: as many of them between ticks as the labels need.
                let years = (found.len() as f32 * label_w / width).ceil().max(1.0) as u32;
                break ticks(t0, t1, years, Unit::Year);
            }
            k += 1;
        }
    });
    // Labels under the rows, and over them too with `topAxis`.
    for &t in &tick_times {
        let at = x(t);
        out.push(shapes::line(Point::new(at, top), Point::new(at, bottom), Paint::Role(Role::Grid), 1.0));
        let label = fonts.lay(&Label::plain(&format_date(t, &format)), f * 0.8, false, None);
        label.draw(at, bottom + f * 0.3, Align::Middle, Paint::Role(Role::SecondaryText), &mut out);
        if g.top_axis {
            label.draw(at, top - f * 0.3 - label.h, Align::Middle, Paint::Role(Role::SecondaryText), &mut out);
        }
    }

    // Bars, and their names inside them or beside them.
    for (i, task) in g.tasks.iter().enumerate() {
        let y = row_y[i] + (row - bar) / 2.0;
        let (a, b) = (x(task.start), x(task.end));
        let fill = if task.done {
            Paint::Role(Role::Done)
        } else if task.active {
            Paint::Role(Role::Active)
        } else if task.crit {
            Paint::Role(Role::Critical)
        } else {
            Paint::Role(Role::Series(SECTION_COLORS[task.section % SECTION_COLORS.len()]))
        };
        let (stroke, stroke_width) = if task.crit && (task.done || task.active) { (Paint::Role(Role::Critical), 2.0) } else { (Paint::None, 0.0) };
        let name = fonts.lay(&Label::parse(&task.name), size, false, None);
        let center_y = y + bar / 2.0;
        if task.milestone {
            let c = Point::new((a + b) / 2.0, center_y);
            let points = vec![Point::new(c.x, c.y - half), Point::new(c.x + half, c.y), Point::new(c.x, c.y + half), Point::new(c.x - half, c.y)];
            out.push(shapes::polygon(points, fill, stroke, stroke_width));
            name.draw(c.x + half + f * 0.4, center_y - name.h / 2.0, Align::Start, Paint::Role(Role::Text), &mut out);
            continue;
        }
        out.push(shapes::rect(Rect::new(a, y, (b - a).max(1.0), bar), 3.0, fill, stroke, stroke_width));
        if name.w + f * 0.8 <= b - a {
            name.draw((a + b) / 2.0, center_y - name.h / 2.0, Align::Middle, Paint::Role(Role::Text), &mut out);
        } else if b + f * 0.4 + name.w <= x0 + width + f * 8.0 || a - x0 < name.w + f * 0.4 {
            name.draw(b + f * 0.4, center_y - name.h / 2.0, Align::Start, Paint::Role(Role::Text), &mut out);
        } else {
            name.draw(a - f * 0.4, center_y - name.h / 2.0, Align::End, Paint::Role(Role::Text), &mut out);
        }
    }

    for &(s, band_top, height) in &bands {
        let block = &titles[s];
        block.draw(0.0, band_top + (height - block.h) / 2.0, Align::Start, Paint::Role(Role::Text), &mut out);
    }
    titled(&mut out, title, fonts);
    Diagram { width: 0.0, height: 0.0, shapes: out }
}
