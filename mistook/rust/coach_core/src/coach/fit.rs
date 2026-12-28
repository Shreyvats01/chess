//! Fitting FSRS to this player's reviews.

use super::*;

/// A snapshot of the review log for the FSRS optimiser, taken by
/// [`Coach::optimise_job`]. Fitting it needs no access to the coach.
#[derive(Debug, Clone)]
pub struct OptimiseJob {
    log: Vec<LoggedReview>,
    reviews: u64,
}

impl OptimiseJob {
    /// Fits FSRS to the snapshot. This is the slow part.
    pub fn fit(&self) -> Result<FittedParams> {
        Ok(FittedParams { params: memory::optimise(&self.log)?, reviews: self.reviews })
    }
}

/// Parameters fitted by [`OptimiseJob::fit`], for [`Coach::adopt_params`].
#[derive(Debug, Clone)]
pub struct FittedParams {
    params: Vec<f32>,
    reviews: u64,
}

impl Coach {
    /// Fits FSRS to this player's reviews when there are enough new ones.
    /// Returns whether new parameters were adopted.
    ///
    /// The fit takes seconds on a phone. Callers that share the coach
    /// between threads use [`Coach::optimise_job`], run
    /// [`OptimiseJob::fit`] without holding the coach, then
    /// [`Coach::adopt_params`], as `coach_api` does.
    pub fn maybe_optimise(&mut self) -> Result<bool> {
        match self.optimise_job()? {
            Some(job) => {
                let fitted = job.fit()?;
                self.adopt_params(fitted)
            }
            None => Ok(false),
        }
    }

    /// The review log to fit, when 200 reviews have been added since the
    /// last fit (and there are enough in all).
    pub fn optimise_job(&self) -> Result<Option<OptimiseJob>> {
        let count = self.store.review_count()?;
        let last: u64 = self.store.get_json("fsrs_reviews_at_fit")?.unwrap_or(0);
        if (count as usize) < memory::MIN_REVIEWS_TO_OPTIMISE || count < last + 200 {
            return Ok(None);
        }
        let log: Vec<LoggedReview> = self
            .store
            .review_log()?
            .into_iter()
            .filter_map(|(card, at_ms, g)| Grade::from_u32(g).map(|grade| LoggedReview { card, at_ms, grade }))
            .collect();
        Ok(Some(OptimiseJob { log, reviews: count }))
    }

    /// Adopts parameters from [`OptimiseJob::fit`], unless a fit of a newer
    /// log was adopted in the meantime. Returns whether they were adopted.
    pub fn adopt_params(&mut self, fitted: FittedParams) -> Result<bool> {
        let last: u64 = self.store.get_json("fsrs_reviews_at_fit")?.unwrap_or(0);
        if fitted.reviews <= last {
            return Ok(false);
        }
        let retention: f32 = self.store.get_json("retention")?.unwrap_or(memory::DEFAULT_RETENTION);
        self.memory = Memory::new(&fitted.params, retention)?;
        self.store.set_json("fsrs_params", &fitted.params)?;
        self.store.set_json("fsrs_reviews_at_fit", &fitted.reviews)?;
        Ok(true)
    }

    /// The card's memory and when it was last seen, for tests and tools.
    pub fn card(&self, id: i64) -> Result<Option<CardRow>> {
        self.store.card(id)
    }

    #[doc(hidden)]
    pub fn card_memory(&self, id: i64) -> Result<Option<(CardMemory, i64)>> {
        Ok(self.store.card(id)?.and_then(|c| c.memory.zip(c.last_ms)))
    }
}

#[cfg(test)]
mod tests {
    use super::super::*;
    use crate::util::{DAY_MS, Rng};

    fn coach_with_reviews(name: &str, reviews: usize) -> Coach {
        let path = std::env::temp_dir().join(format!("coach-optimise-{name}-{}.sqlite", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let coach = Coach::open(&path, 1).unwrap();
        // Cards reviewed every few days by a learner who forgets fast.
        let mut rng = Rng::new(3);
        let per_card = 6;
        for card in 0..(reviews / per_card) as i64 {
            let mut t = 1_700_000_000_000 + card * 3_600_000;
            for _ in 0..per_card {
                let grade = if rng.f64() < 0.7 { Grade::Good } else { Grade::Again };
                coach.store.log_review(card, t, grade as u32, 5_000, true).unwrap();
                t += rng.range_i64(1, 6) * DAY_MS;
            }
        }
        coach
    }

    #[test]
    fn fits_outside_the_coach_and_adopts_only_newer_logs() {
        let coach = coach_with_reviews("adopt", 300);
        assert!(coach.optimise_job().unwrap().is_none(), "too few reviews to fit");

        let mut coach = coach_with_reviews("adopt2", 480);
        let job = coach.optimise_job().unwrap().expect("enough reviews");
        let fitted = job.fit().unwrap();
        assert!(coach.adopt_params(fitted.clone()).unwrap());
        assert!(coach.memory.is_personal());
        // The same fit again, or one of an older log, is not adopted.
        assert!(!coach.adopt_params(fitted).unwrap());
        // Nothing to do until 200 more reviews come in.
        assert!(coach.optimise_job().unwrap().is_none());
        assert!(!coach.maybe_optimise().unwrap());
    }
}
