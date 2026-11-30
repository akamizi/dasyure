with Ada.Strings.Unbounded;

with Stabbypossum_HTTP_Response;

--  A page built a piece at a time on the heap.  A page made as one String
--  -- pieces joined with "&", a function returning the whole text -- is
--  made on the secondary stack of the task that serves it, and a task
--  keeps the largest room its secondary stack ever took: one big page
--  and the task holds that much for good.  Here each piece passes through
--  on its own, and the text grows on the heap, where it is freed with the
--  response.  Limited, so a page is never copied, and never turned back
--  into one String.
package Stabbypossum_Page is

   type Page is limited private;

   procedure Add (Item : in out Page; Text : String);
   procedure Add (Item : in out Page; Text : Ada.Strings.Unbounded.Unbounded_String);

   function Length (Item : Page) return Natural;

   --  The response with the page as its body, handed over, not copied.
   function Respond
     (Item         : Page;
      Content_Type : String;
      Status_Code  : Stabbypossum_HTTP_Response.Status_Number := 200)
      return Stabbypossum_HTTP_Response.Data;

private

   type Page is limited record
      Text : Ada.Strings.Unbounded.Unbounded_String;
   end record;

end Stabbypossum_Page;
