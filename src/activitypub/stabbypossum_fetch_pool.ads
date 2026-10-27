--  Requests to remote servers that do not depend on one another, made at
--  the same time: up to Max_Parallel at once, so a batch takes as long as
--  its slowest request, not as long as all of them one after the other.
--
--  The pool is the caller and Max_Parallel - 1 tasks, each making the
--  same request the code makes one at a time, with every guard and every
--  timeout that goes with it.  The caller works on its own batch too, so
--  a batch never waits for a free task, and a batch started inside
--  another one cannot stall.  Work (Index) is called once for each Index
--  in 1 .. Count, from
--  any task, in any order: it must touch only what is its own -- its own
--  slot of an array the caller reads once Run_All has returned.
package Stabbypossum_Fetch_Pool is

   Max_Parallel : constant := 8;

   --  Returns once every Work (Index) has returned.  An exception in one
   --  is logged and that Index left as Work left it; the others go on.
   procedure Run_All
     (Count : Natural;
      Work  : not null access procedure (Index : Positive));

end Stabbypossum_Fetch_Pool;
