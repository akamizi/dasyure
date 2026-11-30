--  A task's secondary stack never gives back the room it took
--  (Stabbypossum_Page).  After each piece of work the task notes what it
--  did; when its high-water mark has passed a new threshold -- 1, 2, 4
--  MiB and on, each power of two once per task -- one INFO line says
--  which task, how much, and what it was doing then.  Nothing changes but
--  the log: the lines show which pages and jobs to build on the heap.
package Stabbypossum_SS_Watch is

   procedure Note (What : String);

end Stabbypossum_SS_Watch;
