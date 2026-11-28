--  The Home timeline's filters of Mastodon 5 (doc/block-rules.md): each
--  one, when asked for, leaves out one kind of post; they combine, and
--  none asked for leaves everything in.
package Stabbypossum_Home_Filter_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Home_Filters is record
      Exclude_Direct  : Boolean := False;
      Exclude_Reblogs : Boolean := False;
      Exclude_Quotes  : Boolean := False;
      Exclude_Replies : Boolean := False;
   end record;

   --  What a post is.  A reply to oneself (a thread) is not a reply to
   --  somebody else.
   type Post_Kind is record
      Direct           : Boolean := False;
      Reblog           : Boolean := False;
      Quote            : Boolean := False;
      Reply_To_Another : Boolean := False;
   end record;

   function Shown (Filters : Home_Filters; Post : Post_Kind) return Boolean
     with
       Global => null,
       Post =>
         Shown'Result =
           not ((Filters.Exclude_Direct and then Post.Direct)
                or else (Filters.Exclude_Reblogs and then Post.Reblog)
                or else (Filters.Exclude_Quotes and then Post.Quote)
                or else (Filters.Exclude_Replies and then Post.Reply_To_Another));

   function Any (Filters : Home_Filters) return Boolean is
     (Filters.Exclude_Direct or else Filters.Exclude_Reblogs
      or else Filters.Exclude_Quotes or else Filters.Exclude_Replies);
end Stabbypossum_Home_Filter_Helpers;
