--  How long something waits before it counts.
--
--  The penalty for a bad standing is delay, never refusal.  A refusal
--  tells the sender what happened and costs them nothing; they try
--  again from somewhere else.  A delay costs them the thing they came
--  for -- a spammer's link is worthless two days late, an argument
--  arrives after the argument is over -- and it costs us nothing to
--  keep, because the spool already holds a job until its hour comes.
--
--  Nothing here says "no".  Everything here says "later", and this is
--  the one place that turns what is known about a sender into how much
--  later, so a new reason to hold something is a new field here and not
--  a new penalty somewhere else.
--
--  The hold is not a sentence passed once.  A held message wakes, asks
--  again, and goes on its way the moment the reason for holding it is
--  gone -- an instance that starts answering the probes releases its
--  own backlog without anybody intervening.  That is why the decision
--  takes how long the thing has already waited: the question is never
--  "has the clock run out" but "is there still a reason".
--
--  Opaque is not an accusation: it means we cannot see.  An instance
--  that answers none of the three probes gives us no way to tell
--  whether it has blocked us, so we cannot distinguish being ignored
--  from being refused.  Holding its traffic is what we do in place of
--  guessing -- it neither believes the instance nor punishes it for
--  something we have not established.
package Stabbypossum_Tarpit_Policy
  with SPARK_Mode
is
   pragma Pure;

   --  A probability held as an integer, ten thousand to the whole, so
   --  that nothing here needs floating point and the package stays
   --  Pure and provable on the compiler that builds the image.
   subtype Basis_Points is Natural range 0 .. 10_000;

   --  Half.  Below it nothing is delayed at all, whatever else is true.
   Neutral_Basis_Points : constant Basis_Points := 5_000;

   --  Votes are counted, not weighed, and the ceiling is here so the
   --  arithmetic below cannot overflow rather than because anybody
   --  expects to reach it.
   subtype Vote_Count is Natural range 0 .. 100_000;

   --  The prior, as a number of reactions we pretend already happened,
   --  spread at the federation's own rate.  It is what stops a single
   --  dislike reading as certainty: with ten imaginary reactions behind
   --  it, one real one moves the score to a tenth, not to all of it.
   --  It is also the only knob -- at ten a host needs about ninety
   --  dislikes to reach nine tenths, at five about forty-five.
   Prior_Weight : constant := 10;

   --  What is known about whoever sent this.  A record rather than a
   --  list of parameters so that the next thing we learn to measure is
   --  a field with a default, and every existing caller keeps compiling
   --  and keeps meaning what it meant: all zeros is a host nobody has
   --  reacted to, which scores at the base rate and is never delayed.
   --
   --  Local_Users is not a fact about the sender.  It is the
   --  community the sender is judged against, and it lives here
   --  because the judgement needs both and this is the thing that
   --  travels to the judgement.
   --
   --  Accounts, not active accounts.  Every account is a voice that
   --  could be cast, and an earlier name for this field said "active"
   --  while nothing measured activity.  It is what the landing page
   --  lists, counted rather than rendered.
   type Sender_Standing is record
      Instance_Is_Opaque : Boolean      := False;
      Likes              : Vote_Count   := 0;
      Dislikes           : Vote_Count   := 0;
      Dislike_Voters     : Vote_Count   := 0;
      Local_Users        : Vote_Count   := 0;
      Base_Rate          : Basis_Points := 0;
   end record;

   --  How likely the next reaction to this host is to be a dislike.
   --  A proportion and not a count, so it means the same thing on an
   --  instance with one reader and on one with two hundred.
   function Shit (Standing : Sender_Standing) return Basis_Points
     with
       Global => null,
       Post =>
         (if Standing.Dislikes = 0 then Shit'Result <= Standing.Base_Rate);

   --  Did enough different people say so.  A proportion cannot answer
   --  this -- ten dislikes from one person and ten from ten give the
   --  same score -- so breadth is asked separately, and it is what
   --  keeps one furious reader from delaying a host for everybody
   --  else.
   --
   --  A quarter of the community, never fewer than one and never more
   --  than three.  The floor is so that on an instance with a single
   --  reader the question degenerates and repetition carries the weight
   --  instead.  The ceiling is because a fraction alone turns into a
   --  quorum nobody can reach: a pile-on aimed at two people, or coming
   --  from a host only a corner of the instance follows, is seen by
   --  three and never by a quarter of a hundred.  One person cannot do
   --  this; three can, at any size.
   function Breadth_Met (Standing : Sender_Standing) return Boolean
     with Global => null;

   --  How many different readers this instance's size demands.  A
   --  quarter of them, floored at one and capped at three.
   function Required_Voters (Standing : Sender_Standing) return Positive
     with Global => null;

   --  Whether the score is allowed to delay anything at all here.
   --
   --  Below five readers a quarter of the community is one person, so
   --  breadth asks nothing and the score would be one reader's mood
   --  with a probability attached.  But the reason to switch it off
   --  is not that it would be unfair -- it is that it would be
   --  redundant.  On an instance that small the person doing the
   --  voting is the admin, and the admin already has the nuke.  There
   --  is nothing to democratise about one person's decision: they can
   --  simply say no, and saying no is a button they already have.
   --
   --  Five is not a constant anybody chose.  It is where a quarter
   --  first exceeds one.
   --
   --  Votes are still recorded below it.  The day an instance grows
   --  past four the score starts with the history already gathered
   --  rather than from nothing.  Opacity is unaffected: it was never
   --  about what anybody thinks.
   function Score_Applies (Standing : Sender_Standing) return Boolean
     with
       Global => null,
       Post => Score_Applies'Result = (Required_Voters (Standing) >= 2);

   --  The penalty itself, and therefore also how long a held message
   --  waits before asking again: reception stamps it with now plus
   --  this, and when that moment comes the question is put afresh.
   --  Two days is long enough that nothing time-sensitive survives it
   --  and short enough that a correspondent behind a merely misbuilt
   --  instance is not cut off for good.
   Opaque_Instance_Delay_Seconds : constant := 48 * 60 * 60;

   --  The longest anything is held, counted over the whole hold and not
   --  per hop.  This is a statement about us, not about how bad a
   --  sender may get: a held job occupies the spool for every second of
   --  it, so an unbounded hold is an unbounded promise to store
   --  whatever arrives -- and whoever floods us is exactly who ends up
   --  here.  When the term is served the message goes through: the
   --  delay was the penalty, and it has been paid.
   Max_Hold_Seconds : constant := 30 * 24 * 60 * 60;

   type Tarpit_Decision is (Release_Now, Hold_Again);

   --  How long a host's own score costs it.  Nothing at all up to one
   --  half, then straight from there to the ceiling, so that crossing
   --  the line costs hours rather than days and the penalty grows with
   --  the evidence instead of arriving as a step.
   --
   --  The top is never spent: the prior in the denominator keeps any
   --  finite number of dislikes below certainty, so the practical
   --  ceiling sits a little under the whole term.  That is a property
   --  and not a shortfall -- there is always somewhere worse to go.
   function Score_Delay_Seconds (Standing : Sender_Standing) return Natural
     with
       Global => null,
       Post =>
         Score_Delay_Seconds'Result <= Max_Hold_Seconds
         and then
           (if Shit (Standing) <= Neutral_Basis_Points
              or else not Score_Applies (Standing)
            then Score_Delay_Seconds'Result = 0);

   --  Two reasons to hold, and they do not merge.  Opaque means we
   --  cannot see -- a statement about our knowledge, not about the
   --  sender's conduct -- and keeps its own flat term.  A bad score is
   --  a statement about conduct, and has to be earned by enough people
   --  saying so.  A host can be both, and then the longer wait wins.
   function Is_Tarpitted (Standing : Sender_Standing) return Boolean
     with
       Global => null,
       Post   =>
         Is_Tarpitted'Result =
           (Standing.Instance_Is_Opaque
            or else (Score_Applies (Standing)
                     and then Breadth_Met (Standing)
                     and then Shit (Standing) > Neutral_Basis_Points));

   --  Held_For_Seconds is how long this message has been waiting
   --  already, zero the first time it is asked.
   function Decide
     (Standing         : Sender_Standing;
      Held_For_Seconds : Natural) return Tarpit_Decision
     with
       Global => null,
       Post   =>
         Decide'Result =
           (if not Is_Tarpitted (Standing) then Release_Now
            elsif Held_For_Seconds >= Max_Hold_Seconds then Release_Now
            else Hold_Again);

   --  How long until this message asks again.  Zero when it is going
   --  through now, and never past the point where the whole term is up,
   --  so a hold cannot overshoot its own ceiling by one interval.
   function Next_Delay_Seconds
     (Standing         : Sender_Standing;
      Held_For_Seconds : Natural) return Natural
     with
       Global => null,
       Post   =>
         Next_Delay_Seconds'Result <= Max_Hold_Seconds
         and then
           (if Decide (Standing, Held_For_Seconds) = Release_Now
            then Next_Delay_Seconds'Result = 0);

end Stabbypossum_Tarpit_Policy;
